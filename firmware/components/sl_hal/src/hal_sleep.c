/**
 * @file hal_sleep.c
 * @brief Deep-sleep preparation and EXT0 (TTP229 SDO) + EXT1 (Setup Button) wakeup.
 */

#include "hal_internal.h"
#include "sl_board_pins.h"
#include "sl_hal.h"
#include "driver/rtc_io.h"
#include "esp_idf_version.h"
#include "esp_log.h"
#include "esp_sleep.h"

static const char *TAG = "SL_HAL_SLEEP";

void sl_hal_enter_deep_sleep(void)
{
    hal_lock_cut_power();
    sl_hal_led_set(false, false);
    hal_oled_power_off();

    const int wake_level = (CONFIG_SL_TTP229_ACTIVE_LOW != 0) ? 0 : 1;

    (void)esp_sleep_pd_config(ESP_PD_DOMAIN_RTC_PERIPH, ESP_PD_OPTION_ON);
    (void)rtc_gpio_init(SL_PIN_TTP229_SDO);
    (void)rtc_gpio_set_direction(SL_PIN_TTP229_SDO, RTC_GPIO_MODE_INPUT_ONLY);
    if (wake_level == 0) {
        (void)rtc_gpio_pullup_en(SL_PIN_TTP229_SDO);
        (void)rtc_gpio_pulldown_dis(SL_PIN_TTP229_SDO);
    } else {
        (void)rtc_gpio_pullup_dis(SL_PIN_TTP229_SDO);
        (void)rtc_gpio_pulldown_en(SL_PIN_TTP229_SDO);
    }

    (void)esp_sleep_enable_ext0_wakeup(SL_PIN_TTP229_SDO, wake_level);

    const uint64_t setup_mask = (1ULL << (uint32_t)SL_PIN_SETUP_BTN);
#if ESP_IDF_VERSION >= ESP_IDF_VERSION_VAL(5, 3, 0)
    (void)esp_sleep_enable_ext1_wakeup_io(setup_mask, ESP_EXT1_WAKEUP_ALL_LOW);
#else
    (void)esp_sleep_enable_ext1_wakeup(setup_mask, ESP_EXT1_WAKEUP_ALL_LOW);
#endif

    ESP_LOGI(TAG, "Entering ESP32 Deep-sleep (EXT0=GPIO%d lvl=%d, EXT1=GPIO%d LOW).",
             (int)SL_PIN_TTP229_SDO, wake_level, (int)SL_PIN_SETUP_BTN);
    esp_deep_sleep_start();
}
