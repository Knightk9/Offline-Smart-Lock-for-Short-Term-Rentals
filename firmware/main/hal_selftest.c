/**
 * @file hal_selftest.c
 * @brief Stage 1 interactive hardware verification for Sodocha.md wiring.
 */

#include "hal_selftest.h"
#include "sl_hal.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdio.h>

static const char *TAG = "SL_SELFTEST";

void sl_hal_selftest_run(void)
{
    uint32_t rtc_utc = 0U;
    const esp_err_t rtc_err = sl_hal_rtc_get_utc(&rtc_utc);
    const uint16_t batt_mv = sl_hal_battery_read_mv();

    ESP_LOGI(TAG, "=== STAGE 1 HARDWARE SELFTEST START ===");
    ESP_LOGI(TAG, "OLED online=%u | RTC err=%s utc=%lu | Batt=%u mV | DoorClosed=%u | SetupBtn=%u",
             sl_hal_oled_is_online() ? 1U : 0U,
             esp_err_to_name(rtc_err),
             (unsigned long)rtc_utc,
             (unsigned)batt_mv,
             sl_hal_door_is_closed() ? 1U : 0U,
             sl_hal_setup_btn_pressed() ? 1U : 0U);

    char line0[22];
    char line1[22];
    char line2[22];
    char line3[22];

    (void)snprintf(line0, sizeof(line0), "SELFTEST MODE");
    (void)snprintf(line1, sizeof(line1), "RTC:%s",
                   (rtc_err == ESP_OK) ? "OK" :
                   ((rtc_err == ESP_ERR_INVALID_STATE) ? "OSF=1" : "ERR"));
    (void)snprintf(line2, sizeof(line2), "BAT:%umV", (unsigned)batt_mv);
    (void)snprintf(line3, sizeof(line3), "LED/BUZ/MOTOR TEST");
    sl_hal_oled_print_line(0U, line0);
    sl_hal_oled_print_line(1U, line1);
    sl_hal_oled_print_line(2U, line2);
    sl_hal_oled_print_line(3U, line3);

    ESP_LOGI(TAG, "Testing Red LED...");
    sl_hal_led_set(false, true);
    vTaskDelay(pdMS_TO_TICKS(350U));

    ESP_LOGI(TAG, "Testing Green LED...");
    sl_hal_led_set(true, false);
    vTaskDelay(pdMS_TO_TICKS(350U));
    sl_hal_led_set(false, false);

    ESP_LOGI(TAG, "Testing Buzzer (2 beeps)...");
    sl_hal_buzzer_beep(80U, 2U);

    ESP_LOGI(TAG, "Testing Motor UNLOCK -> wait 800ms -> LOCK...");
    (void)sl_hal_lock_unlock();
    vTaskDelay(pdMS_TO_TICKS(800U));
    (void)sl_hal_lock_lock();

    ESP_LOGI(TAG, "Entering interactive loop: touch keys (press # to toggle motor).");

    char     last_key      = '-';
    uint16_t last_raw      = 0U;
    int64_t  last_ui_ms    = 0;

    while (true) {
        const uint16_t raw = sl_hal_keypad_read_raw();
        const char     key = sl_hal_keypad_get_key();

        if (raw != last_raw) {
            last_raw = raw;
            if (raw != 0U) {
                ESP_LOGI(TAG, "TTP229 raw=0x%04X", (unsigned)raw);
            }
        }

        if (key != '\0') {
            last_key = key;
            ESP_LOGI(TAG, "Key pressed: '%c' (raw=0x%04X)", key, (unsigned)raw);
            sl_hal_buzzer_beep(40U, 1U);
            sl_hal_led_set(true, false);

            if (key == '#') {
                if (sl_hal_lock_is_unlocked()) {
                    (void)sl_hal_lock_lock();
                } else {
                    (void)sl_hal_lock_unlock();
                }
            }
            vTaskDelay(pdMS_TO_TICKS(60U));
            sl_hal_led_set(false, false);
        }

        const int64_t now_ms = esp_timer_get_time() / 1000LL;
        if ((now_ms - last_ui_ms) >= 500LL) {
            last_ui_ms = now_ms;
            uint32_t utc = 0U;
            const esp_err_t r_st = sl_hal_rtc_get_utc(&utc);
            const uint16_t mv    = sl_hal_battery_read_mv();
            const bool closed    = sl_hal_door_is_closed();
            const bool setup_dn  = sl_hal_setup_btn_pressed();

            (void)snprintf(line0, sizeof(line0), "SELFTEST %s",
                           sl_hal_lock_is_unlocked() ? "UNLK" : "LOCK");
            (void)snprintf(line1, sizeof(line1), "KEY:%c RAW:%04X",
                           last_key, (unsigned)last_raw);
            (void)snprintf(line2, sizeof(line2), "DR:%s SET:%s",
                           closed ? "CLS" : "OPN",
                           setup_dn ? "DN" : "UP");
            if (r_st == ESP_OK) {
                (void)snprintf(line3, sizeof(line3), "%lu %umV",
                               (unsigned long)utc, (unsigned)mv);
            } else {
                (void)snprintf(line3, sizeof(line3), "RTC:%s %umV",
                               (r_st == ESP_ERR_INVALID_STATE) ? "OSF" : "ERR",
                               (unsigned)mv);
            }

            sl_hal_oled_print_line(0U, line0);
            sl_hal_oled_print_line(1U, line1);
            sl_hal_oled_print_line(2U, line2);
            sl_hal_oled_print_line(3U, line3);

            ESP_LOGI(TAG, "Door=%s Setup=%s Batt=%umV Bolt=%s RTC=%s(%lu)",
                     closed ? "CLOSED" : "OPEN",
                     setup_dn ? "DOWN" : "UP",
                     (unsigned)mv,
                     sl_hal_lock_is_unlocked() ? "UNLOCKED" : "LOCKED",
                     esp_err_to_name(r_st),
                     (unsigned long)utc);
        }

        vTaskDelay(pdMS_TO_TICKS(50U));
    }
}
