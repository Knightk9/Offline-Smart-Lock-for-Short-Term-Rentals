#include "esp_log.h"
#include "sl_ble_gatt.h"
#include "sl_types.h"

static const char *TAG = "SMARTLOCK_MAIN";

void app_main(void)
{
    uint32_t sec_ver  = sl_sec_get_version();
    bool     has_bond = sl_ble_gatt_has_bond();

    ESP_LOGI(TAG, "SmartLock Offline Firmware booted (sl_sec v%lu.%lu.%lu, bonded=%u).",
             (unsigned long)((sec_ver >> 16U) & 0xFFU),
             (unsigned long)((sec_ver >> 8U) & 0xFFU),
             (unsigned long)(sec_ver & 0xFFU),
             has_bond ? 1U : 0U);
}
