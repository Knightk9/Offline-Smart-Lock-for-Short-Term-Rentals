/**
 * @file hal_lock_tb6612.c
 * @brief TB6612FNG + IRF9540N high-side power switch + GA12-N20 6V bolt actuator driver.
 */

#include "hal_internal.h"
#include "sl_board_pins.h"
#include "sl_hal.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static const char *TAG = "SL_HAL_LOCK";

#define MOTOR_LEDC_TIMER    LEDC_TIMER_0
#define MOTOR_LEDC_CHANNEL  LEDC_CHANNEL_0
#define MOTOR_LEDC_MODE     LEDC_LOW_SPEED_MODE
#define MOTOR_PWM_FREQ_HZ   5000U
#define MOTOR_POWER_SETTLE_MS 5U
#define MOTOR_BRAKE_MS        20U

static bool s_is_unlocked = false;

void hal_lock_cut_power(void)
{
    (void)ledc_set_duty(MOTOR_LEDC_MODE, MOTOR_LEDC_CHANNEL, 0U);
    (void)ledc_update_duty(MOTOR_LEDC_MODE, MOTOR_LEDC_CHANNEL);
    (void)gpio_set_level(SL_PIN_TB6612_AIN1, 0U);
    (void)gpio_set_level(SL_PIN_TB6612_AIN2, 0U);
    (void)gpio_set_level(SL_PIN_TB6612_STBY, 0U);
    (void)gpio_set_level(SL_PIN_MOTOR_MOSFET, 0U);
}

esp_err_t hal_lock_init(void)
{
    /* Set safe LOW levels before configuring output directions (glitch-free boot) */
    (void)gpio_set_level(SL_PIN_MOTOR_MOSFET, 0U);
    (void)gpio_set_level(SL_PIN_TB6612_STBY, 0U);
    (void)gpio_set_level(SL_PIN_TB6612_AIN1, 0U);
    (void)gpio_set_level(SL_PIN_TB6612_AIN2, 0U);
    (void)gpio_set_level(SL_PIN_TB6612_PWMA, 0U);

    const uint64_t out_mask =
        (1ULL << (uint32_t)SL_PIN_MOTOR_MOSFET) |
        (1ULL << (uint32_t)SL_PIN_TB6612_STBY) |
        (1ULL << (uint32_t)SL_PIN_TB6612_AIN1) |
        (1ULL << (uint32_t)SL_PIN_TB6612_AIN2);

    const gpio_config_t io_cfg = {
        .pin_bit_mask = out_mask,
        .mode         = GPIO_MODE_OUTPUT,
        .pull_up_en   = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type    = GPIO_INTR_DISABLE,
    };
    esp_err_t err = gpio_config(&io_cfg);
    if (err != ESP_OK) {
        return err;
    }

    const ledc_timer_config_t timer_cfg = {
        .speed_mode      = MOTOR_LEDC_MODE,
        .duty_resolution = LEDC_TIMER_8_BIT,
        .timer_num       = MOTOR_LEDC_TIMER,
        .freq_hz         = MOTOR_PWM_FREQ_HZ,
        .clk_cfg         = LEDC_AUTO_CLK,
    };
    err = ledc_timer_config(&timer_cfg);
    if (err != ESP_OK) {
        return err;
    }

    const ledc_channel_config_t ch_cfg = {
        .gpio_num   = (int)SL_PIN_TB6612_PWMA,
        .speed_mode = MOTOR_LEDC_MODE,
        .channel    = MOTOR_LEDC_CHANNEL,
        .intr_type  = LEDC_INTR_DISABLE,
        .timer_sel  = MOTOR_LEDC_TIMER,
        .duty       = 0U,
        .hpoint     = 0,
    };
    err = ledc_channel_config(&ch_cfg);
    if (err != ESP_OK) {
        return err;
    }

    hal_lock_cut_power();
    s_is_unlocked = false;

    ESP_LOGI(TAG, "Bolt motor actuator initialized (travel=%dms, duty=%d, invert=%d).",
             CONFIG_SL_MOTOR_TRAVEL_MS, CONFIG_SL_MOTOR_PWM_DUTY, CONFIG_SL_MOTOR_INVERT_DIR);
    return ESP_OK;
}

static esp_err_t motor_drive(bool forward)
{
    const bool dir_pin = (CONFIG_SL_MOTOR_INVERT_DIR != 0) ? (!forward) : forward;
    const uint32_t ain1 = dir_pin ? 1U : 0U;
    const uint32_t ain2 = dir_pin ? 0U : 1U;

    (void)gpio_set_level(SL_PIN_MOTOR_MOSFET, 1U);
    vTaskDelay(pdMS_TO_TICKS(MOTOR_POWER_SETTLE_MS));

    (void)gpio_set_level(SL_PIN_TB6612_AIN1, ain1);
    (void)gpio_set_level(SL_PIN_TB6612_AIN2, ain2);
    (void)gpio_set_level(SL_PIN_TB6612_STBY, 1U);

    esp_err_t err = ledc_set_duty(MOTOR_LEDC_MODE, MOTOR_LEDC_CHANNEL,
                                  (uint32_t)CONFIG_SL_MOTOR_PWM_DUTY);
    if (err == ESP_OK) {
        err = ledc_update_duty(MOTOR_LEDC_MODE, MOTOR_LEDC_CHANNEL);
    }
    if (err != ESP_OK) {
        hal_lock_cut_power();
        return err;
    }

    vTaskDelay(pdMS_TO_TICKS((uint32_t)CONFIG_SL_MOTOR_TRAVEL_MS));

    /* Short brake briefly, then cut MOSFET + STBY to achieve 0 mA holding current */
    (void)gpio_set_level(SL_PIN_TB6612_AIN1, 1U);
    (void)gpio_set_level(SL_PIN_TB6612_AIN2, 1U);
    (void)ledc_set_duty(MOTOR_LEDC_MODE, MOTOR_LEDC_CHANNEL, 0U);
    (void)ledc_update_duty(MOTOR_LEDC_MODE, MOTOR_LEDC_CHANNEL);
    vTaskDelay(pdMS_TO_TICKS(MOTOR_BRAKE_MS));

    hal_lock_cut_power();
    return ESP_OK;
}

esp_err_t sl_hal_lock_unlock(void)
{
    const esp_err_t err = motor_drive(true);
    if (err == ESP_OK) {
        s_is_unlocked = true;
        ESP_LOGI(TAG, "Bolt UNLOCKED (MOSFET cut, 0 mA hold).");
    }
    return err;
}

esp_err_t sl_hal_lock_lock(void)
{
    const esp_err_t err = motor_drive(false);
    if (err == ESP_OK) {
        s_is_unlocked = false;
        ESP_LOGI(TAG, "Bolt LOCKED (MOSFET cut, 0 mA hold).");
    }
    return err;
}

bool sl_hal_lock_is_unlocked(void)
{
    return s_is_unlocked;
}
