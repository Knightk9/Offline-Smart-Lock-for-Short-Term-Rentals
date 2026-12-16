/**
 * @file app_ble_bridge.c
 * @brief BLE application-layer callbacks bridging `sl_ble_proto` / NimBLE to `lock_fsm` & `sl_hal`.
 */

#include "app_ble_bridge.h"
#include "esp_log.h"
#include "mbedtls/platform_util.h"
#include "sl_ble_gatt.h"
#include "sl_crypto.h"
#include "sl_hal.h"
#include <string.h>

static const char *TAG = "SL_BLE_BRIDGE";

static void bridge_passkey_cb(uint32_t passkey, void *user_ctx)
{
    (void)user_ctx;
    ESP_LOGW(TAG, ">>> BLE PAIRING PASSKEY: %06lu <<<", (unsigned long)passkey);
    sl_hal_oled_show_passkey(passkey);
}

static sl_status_t bridge_on_provision_confirm(void *user_ctx)
{
    sl_fsm_ctx_t *ctx = (sl_fsm_ctx_t *)user_ctx;
    uint8_t       seed[SL_KEY_SIZE_32B];
    uint32_t      dev_id = 0U;
    sl_status_t   st     = SL_OK;

    if ((ctx == NULL) || (ctx->storage == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    (void)memset(seed, 0, sizeof(seed));
    st = ctx->storage->load_master_seed(seed, &dev_id);
    if (st == SL_OK) {
        st = sl_crypto_derive_keys(seed, dev_id, &ctx->keys);
    }
    mbedtls_platform_zeroize(seed, sizeof(seed));

    if (st != SL_OK) {
        ESP_LOGE(TAG, "Provision confirm key derivation failed (%d).", (int)st);
        return st;
    }

    ctx->device_id              = dev_id;
    ctx->pin_ctx.cfg.device_id  = dev_id;
    ctx->provisioned            = true;
    ctx->pending_provision_done = true;

    /* Ensure a 6-digit Master PIN exists after fresh provisioning */
    uint8_t salt[SL_PBKDF2_SALT_SIZE];
    uint8_t hash[SL_PBKDF2_HASH_SIZE];
    if (ctx->storage->load_master_pin_hash(salt, hash) != SL_OK) {
        static const char k_default_mpin[SL_MASTER_PIN_LEN] = {'1', '2', '3', '4', '5', '6'};
        (void)sl_fsm_save_master_pin(ctx->storage, k_default_mpin);
        ESP_LOGW(TAG, "Initialized default Master PIN '123456' after provisioning.");
    }
    mbedtls_platform_zeroize(salt, sizeof(salt));
    mbedtls_platform_zeroize(hash, sizeof(hash));

    ESP_LOGI(TAG, "Provisioning confirmed! device_id=0x%08lX", (unsigned long)dev_id);
    return SL_OK;
}

static sl_status_t bridge_on_sync_time(uint32_t utc_sec, void *user_ctx)
{
    sl_fsm_ctx_t *ctx = (sl_fsm_ctx_t *)user_ctx;
    if (ctx == NULL) {
        return SL_ERR_INVALID_ARG;
    }

    const esp_err_t err = sl_hal_rtc_set_utc(utc_sec);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "CMD_SYNC_TIME failed to write DS3231: %s", esp_err_to_name(err));
        return SL_ERR_RTC_TAMPER;
    }

    ctx->rtc_trusted        = true;
    ctx->pending_rtc_synced = true;
    ESP_LOGI(TAG, "CMD_SYNC_TIME applied: UTC=%lu, rtc_trusted=true.", (unsigned long)utc_sec);
    return SL_OK;
}

static sl_status_t bridge_on_unlock(void *user_ctx)
{
    sl_fsm_ctx_t *ctx = (sl_fsm_ctx_t *)user_ctx;
    if ((ctx == NULL) || (ctx->storage == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    const uint16_t batt_mv = sl_hal_battery_read_mv();
    const uint8_t  short_id[SL_PIN_SHORT_ID_SIZE] = {
        (uint8_t)(batt_mv & 0xFFU),
        (uint8_t)((batt_mv >> 8U) & 0xFFU),
        0x00U,
        0x00U
    };

    uint32_t log_utc = ctx->ble_ctx.current_utc_sec;
    uint32_t rtc_utc = 0U;
    if (sl_hal_rtc_get_utc(&rtc_utc) == ESP_OK) {
        log_utc = rtc_utc;
    }

    ctx->ble_ctx.lock_state     = 1U;
    ctx->lockout_expire_mono_ms = 0ULL;
    sl_pin_reset_lockout(&ctx->pin_ctx);

    (void)sl_audit_log_append(ctx->storage, log_utc, SL_LOG_EVT_BLE_UNLOCK, 0x00U, short_id);

    ctx->pending_ble_unlock = true;
    ESP_LOGI(TAG, "CMD_UNLOCK accepted (batt=%umV); queued bolt actuation.", (unsigned)batt_mv);
    return SL_OK;
}

static sl_status_t bridge_on_get_logs(uint16_t start_idx,
                                      uint8_t max_count,
                                      uint8_t *out_records,
                                      uint8_t *out_count,
                                      bool *out_has_more,
                                      void *user_ctx)
{
    const sl_fsm_ctx_t *ctx = (const sl_fsm_ctx_t *)user_ctx;
    if ((ctx == NULL) || (ctx->storage == NULL) || (ctx->storage->log_get_page == NULL)) {
        return SL_ERR_STORAGE_IO;
    }
    return ctx->storage->log_get_page(start_idx, max_count, out_records, out_count, out_has_more);
}

static sl_status_t bridge_on_change_master_pin(const char new_pin[SL_MASTER_PIN_LEN], void *user_ctx)
{
    const sl_fsm_ctx_t *ctx = (const sl_fsm_ctx_t *)user_ctx;
    if ((ctx == NULL) || (ctx->storage == NULL)) {
        return SL_ERR_INVALID_ARG;
    }
    const sl_status_t st = sl_fsm_save_master_pin(ctx->storage, new_pin);
    if (st == SL_OK) {
        ESP_LOGI(TAG, "Master PIN updated via BLE CMD_CHANGE_MASTER_PIN.");
    }
    return st;
}

static sl_status_t bridge_on_blacklist_pin(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                           uint32_t expire_hour,
                                           void *user_ctx)
{
    sl_fsm_ctx_t *ctx = (sl_fsm_ctx_t *)user_ctx;
    if ((ctx == NULL) || (ctx->storage == NULL) || (pin_hash == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    const sl_status_t st = sl_pin_revoke(&ctx->pin_ctx, pin_hash, expire_hour);
    if (st == SL_OK) {
        uint32_t log_utc = ctx->ble_ctx.current_utc_sec;
        uint32_t rtc_utc = 0U;
        if (sl_hal_rtc_get_utc(&rtc_utc) == ESP_OK) {
            log_utc = rtc_utc;
        }
        (void)sl_audit_log_append(ctx->storage, log_utc, SL_LOG_EVT_PIN_REVOKED, 0x00U, pin_hash);
        ESP_LOGI(TAG, "PIN revoked via CMD_BLACKLIST_PIN (expire_hr=%lu).",
                 (unsigned long)expire_hour);
    }
    return st;
}

static sl_status_t bridge_on_unpair(void *user_ctx)
{
    sl_fsm_ctx_t *ctx = (sl_fsm_ctx_t *)user_ctx;
    if (ctx == NULL) {
        return SL_ERR_INVALID_ARG;
    }

    mbedtls_platform_zeroize(&ctx->keys, sizeof(ctx->keys));
    sl_pin_reset_lockout(&ctx->pin_ctx);
    ctx->lockout_expire_mono_ms = 0ULL;
    ctx->provisioned            = false;
    ctx->pending_ble_unpair     = true;

    (void)sl_ble_gatt_disconnect_and_clear_bonds();
    ESP_LOGW(TAG, "CMD_UNPAIR executed; clearing BLE bonds and entering SETUP mode.");
    return SL_OK;
}

sl_status_t app_ble_bridge_init(sl_fsm_ctx_t *ctx, bool initial_setup_mode)
{
    if (ctx == NULL) {
        return SL_ERR_INVALID_ARG;
    }

    const sl_ble_callbacks_t cbs = {
        .send_notify          = sl_ble_gatt_send_notify,
        .on_provision_confirm = bridge_on_provision_confirm,
        .on_sync_time         = bridge_on_sync_time,
        .on_unlock            = bridge_on_unlock,
        .on_get_logs          = bridge_on_get_logs,
        .on_change_master_pin = bridge_on_change_master_pin,
        .on_blacklist_pin     = bridge_on_blacklist_pin,
        .on_unpair            = bridge_on_unpair,
        .user_ctx             = ctx,
    };

    sl_status_t st = sl_ble_init(&ctx->ble_ctx, &ctx->keys, &cbs);
    if (st != SL_OK) {
        return st;
    }

    sl_ble_attach_storage(&ctx->ble_ctx, ctx->storage);
    sl_ble_set_provision_state(&ctx->ble_ctx, ctx->device_id, initial_setup_mode, ctx->provisioned);
    app_ble_bridge_sync_telemetry(ctx, 0U);

    const sl_ble_gatt_config_t gatt_cfg = {
        .device_name        = ctx->device_name,
        .proto_ctx          = &ctx->ble_ctx,
        .on_passkey_display = bridge_passkey_cb,
        .passkey_user_ctx   = ctx,
    };

    st = sl_ble_gatt_init(&gatt_cfg);
    if (st == SL_OK) {
        ESP_LOGI(TAG, "BLE GATT initialized as '%s' (device_id=0x%08lX, setup=%u).",
                 ctx->device_name, (unsigned long)ctx->device_id, initial_setup_mode ? 1U : 0U);
    }
    return st;
}

void app_ble_bridge_sync_telemetry(sl_fsm_ctx_t *ctx, uint32_t now_utc_sec)
{
    uint32_t utc = now_utc_sec;
    if (ctx == NULL) {
        return;
    }
    if (utc == 0U) {
        (void)sl_hal_rtc_get_utc(&utc);
    }
    sl_ble_set_runtime_state(&ctx->ble_ctx,
                             ctx->bolt_unlocked ? 1U : 0U,
                             ctx->rtc_trusted,
                             sl_hal_battery_read_mv(),
                             utc);
}
