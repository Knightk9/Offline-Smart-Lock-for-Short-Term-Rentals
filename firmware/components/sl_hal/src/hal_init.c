/**
 * @file hal_init.c
 * @brief Top-level SmartLock HAL initialization sequence.
 */

#include "hal_internal.h"
#include "sl_hal.h"
#include "esp_log.h"

static const char *TAG = "SL_HAL";

esp_err_t sl_hal_init(void)
{
    esp_err_t err = hal_lock_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "hal_lock_init failed: %s", esp_err_to_name(err));
        return err;
    }

    err = hal_io_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "hal_io_init failed: %s", esp_err_to_name(err));
        return err;
    }

    err = hal_keypad_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "hal_keypad_init failed: %s", esp_err_to_name(err));
        return err;
    }

    err = hal_i2c_init();
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "hal_i2c_init failed: %s", esp_err_to_name(err));
        return err;
    }

    /* Missing OLED or DS3231 on breadboard is reported cleanly without aborting boot */
    (void)hal_oled_init();
    (void)hal_rtc_init();

    ESP_LOGI(TAG, "SmartLock HAL initialization complete (OLED=%u, RTC_OK=%u).",
             sl_hal_oled_is_online() ? 1U : 0U,
             sl_hal_rtc_is_healthy() ? 1U : 0U);
    return ESP_OK;
}
