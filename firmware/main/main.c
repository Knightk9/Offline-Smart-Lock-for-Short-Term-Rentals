/**
 * @file main.c
 * @brief SmartLock Offline ESP32 Firmware Entry Point.
 */

#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "hal_selftest.h"
#include "lock_fsm.h"
#include "sdkconfig.h"
#include "sl_hal.h"
#include "sl_storage.h"
#include "sl_types.h"

static const char *TAG = "SMARTLOCK_MAIN";

#define SL_MAIN_LOOP_PERIOD_MS 20U

/* Static FSM context in BSS (MISRA-C: zero dynamic allocation) */
static sl_fsm_ctx_t s_fsm_ctx;

void app_main(void)
{
    const uint32_t sec_ver = sl_sec_get_version();
    ESP_LOGI(TAG, "SmartLock Offline Firmware booting (sl_sec v%lu.%lu.%lu)...",
             (unsigned long)((sec_ver >> 16U) & 0xFFU),
             (unsigned long)((sec_ver >> 8U) & 0xFFU),
             (unsigned long)(sec_ver & 0xFFU));

    if (sl_hal_init() != ESP_OK) {
        ESP_LOGE(TAG, "HAL initialization failed; halting.");
        return;
    }

#if CONFIG_SL_SELFTEST_MODE
    sl_hal_selftest_run();
#else
    const sl_storage_if_t *storage = sl_storage_esp_nvs_get();
    if (sl_fsm_init(&s_fsm_ctx, storage) != SL_OK) {
        ESP_LOGE(TAG, "FSM initialization failed; halting.");
        sl_hal_oled_print_line(0U, "BOOT ERROR");
        return;
    }

    uint32_t rtc_utc = 0U;
    (void)sl_hal_rtc_get_utc(&rtc_utc);

    ESP_LOGI(TAG, "============================================================");
    ESP_LOGI(TAG, "  SMARTLOCK READY | Dev=%s (0x%08lX)",
             s_fsm_ctx.device_name, (unsigned long)s_fsm_ctx.device_id);
    ESP_LOGI(TAG, "  Provisioned=%u | RTC_Trusted=%u (UTC=%lu) | Batt=%umV",
             s_fsm_ctx.provisioned ? 1U : 0U,
             s_fsm_ctx.rtc_trusted ? 1U : 0U,
             (unsigned long)rtc_utc,
             (unsigned)sl_hal_battery_read_mv());
#if CONFIG_SL_DEMO_MODE
    ESP_LOGW(TAG, "  DEMO MODE ON: Master PIN = '123456#' | Gen 9d PIN: tools/demo/gen_pin.py");
#endif
    ESP_LOGI(TAG, "============================================================");

    while (true) {
        const uint64_t now_mono_ms = (uint64_t)(esp_timer_get_time() / 1000LL);
        sl_fsm_step(&s_fsm_ctx, now_mono_ms);
        vTaskDelay(pdMS_TO_TICKS(SL_MAIN_LOOP_PERIOD_MS));
    }
#endif
}
