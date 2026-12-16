/**
 * @file hal_keypad_ttp229.c
 * @brief Non-blocking 2-wire serial scanner for 16-key TTP229 touch keypad.
 */

#include "hal_internal.h"
#include "sl_board_pins.h"
#include "sl_hal.h"
#include "driver/gpio.h"
#include "esp_log.h"
#include "esp_rom_sys.h"
#include "esp_timer.h"

static const char *TAG = "SL_HAL_KEYPAD";

#define TTP229_NUM_KEYS         16U
#define TTP229_HALF_CLK_US      25U
#define TTP229_MIN_FRAME_GAP_US 3000LL
#define TTP229_DEBOUNCE_US      40000LL
#define TTP229_RELEASE_US       25000LL

static uint16_t s_last_raw           = 0U;
static int64_t  s_last_scan_us       = 0;
static uint16_t s_candidate_mask     = 0U;
static int64_t  s_candidate_since_us = 0;
static uint16_t s_prev_stable_mask   = 0U;
static int64_t  s_release_since_us   = 0;

static char map_pad_to_char(uint8_t pad_idx_0_15)
{
#if CONFIG_SL_TTP229_4X4_PHONE_MAP
    /* Optional 4x4 matrix silkscreen:
     *  1  2  3  A
     *  4  5  6  B
     *  7  8  9  C
     *  *  0  #  D
     */
    static const char k_map[TTP229_NUM_KEYS] = {
        '1', '2', '3', '\0',
        '4', '5', '6', '\0',
        '7', '8', '9', '\0',
        '*', '0', '#', '\0'
    };
#else
    /* Standard linear TTP229-16 numbering: 1..9 -> '1'..'9', 10='*', 11='0', 12='#' */
    static const char k_map[TTP229_NUM_KEYS] = {
        '1', '2', '3', '4',
        '5', '6', '7', '8',
        '9', '*', '0', '#',
        '\0', '\0', '\0', '\0'
    };
#endif

    if (pad_idx_0_15 >= TTP229_NUM_KEYS) {
        return '\0';
    }
    return k_map[pad_idx_0_15];
}

esp_err_t hal_keypad_init(void)
{
    const uint32_t scl_idle = (CONFIG_SL_TTP229_ACTIVE_LOW != 0) ? 1U : 0U;
    (void)gpio_set_level(SL_PIN_TTP229_SCL, scl_idle);

    const gpio_config_t scl_cfg = {
        .pin_bit_mask = (1ULL << (uint32_t)SL_PIN_TTP229_SCL),
        .mode         = GPIO_MODE_OUTPUT,
        .pull_up_en   = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type    = GPIO_INTR_DISABLE,
    };
    esp_err_t err = gpio_config(&scl_cfg);
    if (err != ESP_OK) {
        return err;
    }

    const gpio_config_t sdo_cfg = {
        .pin_bit_mask = (1ULL << (uint32_t)SL_PIN_TTP229_SDO),
        .mode         = GPIO_MODE_INPUT,
        .pull_up_en   = (CONFIG_SL_TTP229_ACTIVE_LOW != 0) ? GPIO_PULLUP_ENABLE : GPIO_PULLUP_DISABLE,
        .pull_down_en = (CONFIG_SL_TTP229_ACTIVE_LOW != 0) ? GPIO_PULLDOWN_DISABLE : GPIO_PULLDOWN_ENABLE,
        .intr_type    = GPIO_INTR_DISABLE,
    };
    err = gpio_config(&sdo_cfg);
    if (err != ESP_OK) {
        return err;
    }

    s_last_raw           = 0U;
    s_last_scan_us       = 0;
    s_candidate_mask     = 0U;
    s_candidate_since_us = 0;
    s_prev_stable_mask   = 0U;
    s_release_since_us   = 0;

    ESP_LOGI(TAG, "TTP229 keypad initialized (SCL=GPIO%d, SDO=GPIO%d, active_%s).",
             (int)SL_PIN_TTP229_SCL, (int)SL_PIN_TTP229_SDO,
             (CONFIG_SL_TTP229_ACTIVE_LOW != 0) ? "low" : "high");
    return ESP_OK;
}

uint16_t sl_hal_keypad_read_raw(void)
{
    const int64_t now_us = esp_timer_get_time();
    if ((s_last_scan_us != 0) && ((now_us - s_last_scan_us) < TTP229_MIN_FRAME_GAP_US)) {
        return s_last_raw;
    }

    uint16_t mask = 0U;
    for (uint8_t idx = 0U; idx < TTP229_NUM_KEYS; ++idx) {
#if CONFIG_SL_TTP229_ACTIVE_LOW
        (void)gpio_set_level(SL_PIN_TTP229_SCL, 0U);
        esp_rom_delay_us(TTP229_HALF_CLK_US);
        if (gpio_get_level(SL_PIN_TTP229_SDO) == 0) {
            mask = (uint16_t)(mask | (uint16_t)(1U << idx));
        }
        (void)gpio_set_level(SL_PIN_TTP229_SCL, 1U);
        esp_rom_delay_us(TTP229_HALF_CLK_US);
#else
        (void)gpio_set_level(SL_PIN_TTP229_SCL, 1U);
        esp_rom_delay_us(TTP229_HALF_CLK_US);
        if (gpio_get_level(SL_PIN_TTP229_SDO) != 0) {
            mask = (uint16_t)(mask | (uint16_t)(1U << idx));
        }
        (void)gpio_set_level(SL_PIN_TTP229_SCL, 0U);
        esp_rom_delay_us(TTP229_HALF_CLK_US);
#endif
    }

    s_last_scan_us = esp_timer_get_time();
    s_last_raw     = mask;
    return mask;
}

char sl_hal_keypad_get_key(void)
{
    const uint16_t raw    = sl_hal_keypad_read_raw();
    const int64_t  now_us = esp_timer_get_time();

    if (raw == 0U) {
        s_candidate_mask     = 0U;
        s_candidate_since_us = 0;
        if (s_prev_stable_mask != 0U) {
            if (s_release_since_us == 0) {
                s_release_since_us = now_us;
            } else if ((now_us - s_release_since_us) >= TTP229_RELEASE_US) {
                s_prev_stable_mask = 0U;
                s_release_since_us = 0;
            } else {
                /* Wait for release debounce */
            }
        }
        return '\0';
    }

    s_release_since_us = 0;

    /* Ignore multi-pad touches */
    if ((raw & (raw - 1U)) != 0U) {
        s_candidate_mask     = 0U;
        s_candidate_since_us = 0;
        return '\0';
    }

    if (raw != s_candidate_mask) {
        s_candidate_mask     = raw;
        s_candidate_since_us = now_us;
        return '\0';
    }

    if ((s_prev_stable_mask == 0U) && ((now_us - s_candidate_since_us) >= TTP229_DEBOUNCE_US)) {
        s_prev_stable_mask = raw;
        for (uint8_t idx = 0U; idx < TTP229_NUM_KEYS; ++idx) {
            if ((raw & (uint16_t)(1U << idx)) != 0U) {
                return map_pad_to_char(idx);
            }
        }
    }

    return '\0';
}
