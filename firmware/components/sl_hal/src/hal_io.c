/**
 * @file hal_io.c
 * @brief Buzzer, Green/Red LEDs, Reed Switch (50ms debounce), Setup Button, and ADC1 Battery Monitor.
 */

#include "hal_internal.h"
#include "sl_board_pins.h"
#include "sl_hal.h"
#include "driver/gpio.h"
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#if CONFIG_SL_BUZZER_PASSIVE
#include "driver/ledc.h"
#define BUZZER_LEDC_TIMER   LEDC_TIMER_1
#define BUZZER_LEDC_CHANNEL LEDC_CHANNEL_1
#define BUZZER_LEDC_MODE    LEDC_LOW_SPEED_MODE
#define BUZZER_TONE_HZ      2700U
#endif

#ifdef ADC_ATTEN_DB_12
#define SL_ADC_ATTEN ADC_ATTEN_DB_12
#else
#define SL_ADC_ATTEN ADC_ATTEN_DB_11
#endif

static const char *TAG = "SL_HAL_IO";

static adc_oneshot_unit_handle_t s_adc_handle      = NULL;
static adc_cali_handle_t         s_adc_cali_handle = NULL;
static bool                      s_adc_calibrated  = false;

static bool    s_door_stable_closed  = false;
static bool    s_door_pending_closed = false;
static int64_t s_door_change_us      = 0;

static void buzzer_set(bool on)
{
#if CONFIG_SL_BUZZER_PASSIVE
    (void)ledc_set_duty(BUZZER_LEDC_MODE, BUZZER_LEDC_CHANNEL, on ? 128U : 0U);
    (void)ledc_update_duty(BUZZER_LEDC_MODE, BUZZER_LEDC_CHANNEL);
#else
    (void)gpio_set_level(SL_PIN_BUZZER, on ? 1U : 0U);
#endif
}

esp_err_t hal_io_init(void)
{
    (void)gpio_set_level(SL_PIN_LED_GREEN, 0U);
    (void)gpio_set_level(SL_PIN_LED_RED, 0U);
    (void)gpio_set_level(SL_PIN_BUZZER, 0U);

    uint64_t out_mask = (1ULL << (uint32_t)SL_PIN_LED_GREEN) |
                        (1ULL << (uint32_t)SL_PIN_LED_RED);
#if !CONFIG_SL_BUZZER_PASSIVE
    out_mask |= (1ULL << (uint32_t)SL_PIN_BUZZER);
#endif

    const gpio_config_t out_cfg = {
        .pin_bit_mask = out_mask,
        .mode         = GPIO_MODE_OUTPUT,
        .pull_up_en   = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type    = GPIO_INTR_DISABLE,
    };
    esp_err_t err = gpio_config(&out_cfg);
    if (err != ESP_OK) {
        return err;
    }

#if CONFIG_SL_BUZZER_PASSIVE
    const ledc_timer_config_t b_tmr = {
        .speed_mode      = BUZZER_LEDC_MODE,
        .duty_resolution = LEDC_TIMER_8_BIT,
        .timer_num       = BUZZER_LEDC_TIMER,
        .freq_hz         = BUZZER_TONE_HZ,
        .clk_cfg         = LEDC_AUTO_CLK,
    };
    err = ledc_timer_config(&b_tmr);
    if (err != ESP_OK) {
        return err;
    }
    const ledc_channel_config_t b_ch = {
        .gpio_num   = (int)SL_PIN_BUZZER,
        .speed_mode = BUZZER_LEDC_MODE,
        .channel    = BUZZER_LEDC_CHANNEL,
        .intr_type  = LEDC_INTR_DISABLE,
        .timer_sel  = BUZZER_LEDC_TIMER,
        .duty       = 0U,
        .hpoint     = 0,
    };
    err = ledc_channel_config(&b_ch);
    if (err != ESP_OK) {
        return err;
    }
#endif

    /* GPIO 35 (Door Reed) and GPIO 36 (Setup Button) are input-only with external 10k pull-ups */
    const gpio_config_t in_cfg = {
        .pin_bit_mask = (1ULL << (uint32_t)SL_PIN_DOOR_SENSOR) |
                        (1ULL << (uint32_t)SL_PIN_SETUP_BTN),
        .mode         = GPIO_MODE_INPUT,
        .pull_up_en   = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type    = GPIO_INTR_DISABLE,
    };
    err = gpio_config(&in_cfg);
    if (err != ESP_OK) {
        return err;
    }

    s_door_stable_closed  = (gpio_get_level(SL_PIN_DOOR_SENSOR) == 0);
    s_door_pending_closed = s_door_stable_closed;
    s_door_change_us      = esp_timer_get_time();

    /* ADC1_CH6 (GPIO 34) Battery Voltage Monitor */
    const adc_oneshot_unit_init_cfg_t unit_cfg = {
        .unit_id = SL_BATT_ADC_UNIT,
    };
    err = adc_oneshot_new_unit(&unit_cfg, &s_adc_handle);
    if (err == ESP_OK) {
        const adc_oneshot_chan_cfg_t chan_cfg = {
            .bitwidth = ADC_BITWIDTH_DEFAULT,
            .atten    = SL_ADC_ATTEN,
        };
        err = adc_oneshot_config_channel(s_adc_handle, SL_BATT_ADC_CHANNEL, &chan_cfg);
        if (err != ESP_OK) {
            ESP_LOGW(TAG, "ADC1 channel config failed: %s", esp_err_to_name(err));
        } else {
#if ADC_CALI_SCHEME_LINE_FITTING_SUPPORTED
            const adc_cali_line_fitting_config_t cal_cfg = {
                .unit_id  = SL_BATT_ADC_UNIT,
                .atten    = SL_ADC_ATTEN,
                .bitwidth = ADC_BITWIDTH_DEFAULT,
            };
            if (adc_cali_create_scheme_line_fitting(&cal_cfg, &s_adc_cali_handle) == ESP_OK) {
                s_adc_calibrated = true;
            }
#elif ADC_CALI_SCHEME_CURVE_FITTING_SUPPORTED
            const adc_cali_curve_fitting_config_t cal_cfg = {
                .unit_id  = SL_BATT_ADC_UNIT,
                .chan     = SL_BATT_ADC_CHANNEL,
                .atten    = SL_ADC_ATTEN,
                .bitwidth = ADC_BITWIDTH_DEFAULT,
            };
            if (adc_cali_create_scheme_curve_fitting(&cal_cfg, &s_adc_cali_handle) == ESP_OK) {
                s_adc_calibrated = true;
            }
#endif
        }
    } else {
        ESP_LOGW(TAG, "ADC1 init failed: %s", esp_err_to_name(err));
    }

    ESP_LOGI(TAG, "I/O & ADC1 initialized (door_closed=%u, adc_cali=%u).",
             s_door_stable_closed ? 1U : 0U, s_adc_calibrated ? 1U : 0U);
    return ESP_OK;
}

bool sl_hal_door_is_closed(void)
{
    const bool    raw_closed = (gpio_get_level(SL_PIN_DOOR_SENSOR) == 0);
    const int64_t now_us     = esp_timer_get_time();

    if (raw_closed != s_door_pending_closed) {
        s_door_pending_closed = raw_closed;
        s_door_change_us      = now_us;
    } else if ((raw_closed != s_door_stable_closed) &&
               ((now_us - s_door_change_us) >= ((int64_t)SL_DOOR_DEBOUNCE_MS * 1000LL))) {
        s_door_stable_closed = raw_closed;
    } else {
        /* Debounce window in progress or already stable */
    }

    return s_door_stable_closed;
}

bool sl_hal_setup_btn_pressed(void)
{
    return (gpio_get_level(SL_PIN_SETUP_BTN) == 0);
}

uint16_t sl_hal_battery_read_mv(void)
{
    if (s_adc_handle == NULL) {
        return 0U;
    }

    int32_t sum_raw = 0;
    int32_t valid   = 0;
    for (uint8_t i = 0U; i < 4U; ++i) {
        int raw = 0;
        if (adc_oneshot_read(s_adc_handle, SL_BATT_ADC_CHANNEL, &raw) == ESP_OK) {
            sum_raw += (int32_t)raw;
            ++valid;
        }
    }
    if (valid == 0) {
        return 0U;
    }

    const int avg_raw = (int)(sum_raw / valid);
    int       pin_mv  = 0;
    if (s_adc_calibrated && (s_adc_cali_handle != NULL)) {
        if (adc_cali_raw_to_voltage(s_adc_cali_handle, avg_raw, &pin_mv) != ESP_OK) {
            pin_mv = (avg_raw * 3300) / 4095;
        }
    } else {
        pin_mv = (avg_raw * 3300) / 4095;
    }

    if (pin_mv < 0) {
        pin_mv = 0;
    }
    return (uint16_t)((uint32_t)pin_mv * SL_BATT_DIVIDER_NUM);
}

void sl_hal_buzzer_beep(uint16_t duration_ms, uint8_t repeat)
{
    const uint16_t dur = (duration_ms == 0U) ? 40U : duration_ms;
    const uint8_t  cnt = (repeat == 0U) ? 1U : repeat;

    for (uint8_t i = 0U; i < cnt; ++i) {
        buzzer_set(true);
        vTaskDelay(pdMS_TO_TICKS(dur));
        buzzer_set(false);
        if ((uint8_t)(i + 1U) < cnt) {
            vTaskDelay(pdMS_TO_TICKS(dur));
        }
    }
}

void sl_hal_led_set(bool green_on, bool red_on)
{
    (void)gpio_set_level(SL_PIN_LED_GREEN, green_on ? 1U : 0U);
    (void)gpio_set_level(SL_PIN_LED_RED, red_on ? 1U : 0U);
}
