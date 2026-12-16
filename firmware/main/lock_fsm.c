/**
 * @file lock_fsm.c
 * @brief Deterministic 7-state Core FSM (`BOOT_INIT`, `SLEEP`, `INPUT`, `VERIFY`,
 *        `UNLOCK`, `LOCKOUT`, `SETUP_PROVISION`, `BLE_SYNC`) for SmartLock ESP32.
 */

#include "lock_fsm.h"
#include "app_ble_bridge.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_timer.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/sha256.h"
#include "sdkconfig.h"
#include "sl_ble_gatt.h"
#include "sl_crypto.h"
#include "sl_hal.h"
#include <stdio.h>
#include <string.h>

#ifndef SL_BUILD_EPOCH_UTC
#define SL_BUILD_EPOCH_UTC SL_FSM_FALLBACK_EPOCH_UTC
#endif

static const char *TAG = "SL_FSM";

/* Demo Vector-01 Master_Seed (matches tools/demo/gen_pin.py & crypto_vectors_v1.json) */
static const uint8_t s_demo_master_seed[SL_KEY_SIZE_32B] = {
    0x00U, 0x01U, 0x02U, 0x03U, 0x04U, 0x05U, 0x06U, 0x07U,
    0x08U, 0x09U, 0x0AU, 0x0BU, 0x0CU, 0x0DU, 0x0EU, 0x0FU,
    0x10U, 0x11U, 0x12U, 0x13U, 0x14U, 0x15U, 0x16U, 0x17U,
    0x18U, 0x19U, 0x1AU, 0x1BU, 0x1CU, 0x1DU, 0x1EU, 0x1FU
};
static const uint32_t s_demo_device_id = 0xA1B2C3D4U;

static uint64_t monotonic_ms(void)
{
    return (uint64_t)(esp_timer_get_time() / 1000LL);
}

static void format_device_name(uint32_t device_id, char out_name[16])
{
    static const char k_hex[] = "0123456789ABCDEF";
    const uint16_t    suffix  = (uint16_t)(device_id & 0xFFFFU);
    (void)memcpy(out_name, "SLOCK-", 6U);
    out_name[6]  = k_hex[(suffix >> 12U) & 0x0FU];
    out_name[7]  = k_hex[(suffix >> 8U) & 0x0FU];
    out_name[8]  = k_hex[(suffix >> 4U) & 0x0FU];
    out_name[9]  = k_hex[suffix & 0x0FU];
    out_name[10] = '\0';
}

static void zeroize_pin_buffer(sl_fsm_ctx_t *ctx)
{
    mbedtls_platform_zeroize(ctx->pin_buf, sizeof(ctx->pin_buf));
    ctx->pin_len = 0U;
}

/* Compute pin_short_id = SHA-256(k_pin || BE32(C))[0..3] for 9-digit Offline PIN logs */
static void compute_pin_short_id(const sl_keyset_t *keys,
                                 const char *digits,
                                 uint8_t len,
                                 uint8_t out_short_id[SL_PIN_SHORT_ID_SIZE])
{
    (void)memset(out_short_id, 0, SL_PIN_SHORT_ID_SIZE);
    if ((keys == NULL) || (digits == NULL) || (len != SL_PIN_DIGITS_LEN)) {
        return;
    }

    uint32_t pin_val = 0U;
    for (uint8_t i = 0U; i < len; ++i) {
        if ((digits[i] < '0') || (digits[i] > '9')) {
            return;
        }
        pin_val = (pin_val * 10U) + (uint32_t)((uint8_t)digits[i] - (uint8_t)'0');
    }

    uint8_t input[SL_KEY_SIZE_32B + 4U];
    uint8_t digest[SL_KEY_SIZE_32B];
    (void)memcpy(input, keys->k_pin, SL_KEY_SIZE_32B);
    input[SL_KEY_SIZE_32B]      = (uint8_t)((pin_val >> 24U) & 0xFFU);
    input[SL_KEY_SIZE_32B + 1U] = (uint8_t)((pin_val >> 16U) & 0xFFU);
    input[SL_KEY_SIZE_32B + 2U] = (uint8_t)((pin_val >> 8U) & 0xFFU);
    input[SL_KEY_SIZE_32B + 3U] = (uint8_t)(pin_val & 0xFFU);

    if (mbedtls_sha256(input, sizeof(input), digest, 0) == 0) {
        (void)memcpy(out_short_id, digest, SL_PIN_SHORT_ID_SIZE);
    }

    mbedtls_platform_zeroize(input, sizeof(input));
    mbedtls_platform_zeroize(digest, sizeof(digest));
}

/* 3-step DS3231 anti-tamper check: I2C ACK + OSF + NVS monotonic watermark */
static void check_rtc_integrity(sl_fsm_ctx_t *ctx, uint32_t *out_now_utc)
{
    uint32_t now_utc       = 0U;
    uint32_t saved_utc     = 0U;
    bool     saved_trusted = true;
    uint8_t  tamper_reason = 0U;

    const esp_err_t   rtc_err = sl_hal_rtc_get_utc(&now_utc);
    const sl_status_t load_st = ctx->storage->load_rtc_state(&saved_utc, &saved_trusted);

    if (rtc_err == ESP_FAIL) {
        tamper_reason = 0x01U; /* I2C NACK / timeout */
    } else if (rtc_err == ESP_ERR_INVALID_STATE) {
        tamper_reason = 0x02U; /* DS3231 OSF == 1 */
    } else if (now_utc < SL_RTC_MIN_VALID_UTC) {
        tamper_reason = 0x03U; /* Pre-2026 epoch */
    } else if (load_st == SL_OK) {
        if (!saved_trusted) {
            tamper_reason = 0x04U; /* Latched untrusted until CMD_SYNC_TIME */
        } else if (now_utc < saved_utc) {
            tamper_reason = 0x05U; /* Clock rollback */
        } else if ((saved_utc > 0U) && (now_utc > saved_utc) &&
                   ((now_utc - saved_utc) > SL_RTC_MAX_FUTURE_JUMP_SEC)) {
            tamper_reason = 0x06U; /* Jump > 365 days */
        } else {
            /* Valid monotonic RTC */
        }
    } else {
        /* First boot without saved RTC watermark yet */
    }

    if (tamper_reason != 0U) {
        const bool newly_tampered = ctx->rtc_trusted || ((load_st == SL_OK) && saved_trusted);
        ctx->rtc_trusted = false;
        if (newly_tampered) {
            (void)ctx->storage->save_rtc_state(saved_utc, false);
            (void)sl_audit_log_append(ctx->storage, now_utc, SL_LOG_EVT_RTC_TAMPER,
                                      tamper_reason, NULL);
            sl_hal_oled_show_rtc_error();
            ESP_LOGW(TAG, "RTC_TAMPER triggered (reason=0x%02X, rtc=%lu, saved=%lu).",
                     (unsigned)tamper_reason, (unsigned long)now_utc, (unsigned long)saved_utc);
        }
    } else {
        ctx->rtc_trusted = true;
        if ((load_st != SL_OK) || (now_utc > saved_utc)) {
            (void)ctx->storage->save_rtc_state(now_utc, true);
        }
    }

    if (out_now_utc != NULL) {
        *out_now_utc = now_utc;
    }
}

static void render_input_screen(const sl_fsm_ctx_t *ctx)
{
    char mask_line[22];
    char status_line[22];

    if (!ctx->rtc_trusted) {
        sl_hal_oled_print_line(0U, "RTC ERR - SYNC BLE");
    } else {
        sl_hal_oled_print_line(0U, "ENTER PIN + #");
    }

    uint8_t idx = 0U;
    for (; (idx < ctx->pin_len) && (idx < (uint8_t)(sizeof(mask_line) - 1U)); ++idx) {
        mask_line[idx] = '*';
    }
    mask_line[idx] = '\0';
    sl_hal_oled_print_line(1U, (idx > 0U) ? mask_line : "_");

    (void)snprintf(status_line, sizeof(status_line), "%s %s",
                   ctx->device_name,
                   sl_hal_door_is_closed() ? "CLS" : "OPN");
    sl_hal_oled_print_line(2U, status_line);
    sl_hal_oled_print_line(3U, "*:CLR  #:OK");
}

static void enter_state(sl_fsm_ctx_t *ctx, sl_fsm_state_t next, uint64_t now_mono_ms)
{
    ctx->state          = next;
    ctx->state_enter_ms = now_mono_ms;
    ctx->last_ui_tick_ms = 0ULL;

    switch (next) {
        case SL_STATE_SLEEP:
            zeroize_pin_buffer(ctx);
            sl_hal_led_set(false, false);
            sl_hal_oled_clear();
            if (ctx->adv_active) {
                (void)sl_ble_gatt_stop_adv();
                ctx->adv_active = false;
            }
            ESP_LOGI(TAG, "FSM -> SLEEP");
            break;

        case SL_STATE_INPUT:
            zeroize_pin_buffer(ctx);
            ctx->last_key_ms          = now_mono_ms;
            ctx->forced_alarm_latched = false;
            sl_hal_led_set(false, false);
            if (ctx->provisioned && (!ctx->adv_active)) {
                app_ble_bridge_sync_telemetry(ctx, 0U);
                sl_ble_set_provision_state(&ctx->ble_ctx, ctx->device_id, false, true);
                if (sl_ble_gatt_start_adv(SL_BLE_ADV_MODE_NORMAL) == SL_OK) {
                    ctx->adv_active   = true;
                    ctx->adv_start_ms = now_mono_ms;
                }
            }
            render_input_screen(ctx);
            ESP_LOGI(TAG, "FSM -> INPUT (rtc_trusted=%u)", ctx->rtc_trusted ? 1U : 0U);
            break;

        case SL_STATE_VERIFY:
            sl_hal_oled_print_line(0U, "VERIFYING...");
            sl_hal_oled_print_line(1U, "");
            ESP_LOGI(TAG, "FSM -> VERIFY (len=%u)", (unsigned)ctx->pin_len);
            break;

        case SL_STATE_UNLOCK:
            ctx->door_closed_since_ms = 0ULL;
            if (!ctx->bolt_unlocked) {
                if (sl_hal_lock_unlock() == ESP_OK) {
                    ctx->bolt_unlocked = true;
                }
            }
            sl_hal_led_set(true, false);
            sl_hal_buzzer_beep(200U, 1U);
            sl_hal_oled_print_line(0U, "UNLOCKED");
            sl_hal_oled_print_line(1U, sl_hal_door_is_closed() ? "RELOCK IN 5s" : "DOOR OPEN");
            sl_hal_oled_print_line(2U, "");
            sl_hal_oled_print_line(3U, "");
            app_ble_bridge_sync_telemetry(ctx, 0U);
            ESP_LOGI(TAG, "FSM -> UNLOCK");
            break;

        case SL_STATE_LOCKOUT:
            zeroize_pin_buffer(ctx);
            sl_hal_led_set(false, true);
            sl_hal_buzzer_beep(120U, 3U);
            sl_hal_oled_print_line(0U, "LOCKED OUT!");
            sl_hal_oled_print_line(2U, "BLE UNLOCK OK");
            sl_hal_oled_print_line(3U, "");
            ESP_LOGW(TAG, "FSM -> LOCKOUT (stage=%u)", (unsigned)ctx->pin_ctx.lockout_stage);
            break;

        case SL_STATE_SETUP_PROVISION:
            zeroize_pin_buffer(ctx);
            sl_ble_set_provision_state(&ctx->ble_ctx, ctx->device_id, true, false);
            if (sl_ble_gatt_start_adv(SL_BLE_ADV_MODE_SETUP) == SL_OK) {
                ctx->adv_active   = true;
                ctx->adv_start_ms = now_mono_ms;
            }
            sl_hal_oled_print_line(0U, "SETUP MODE");
            sl_hal_oled_print_line(1U, "PAIR BLE APP");
            sl_hal_oled_print_line(2U, ctx->device_name);
            sl_hal_oled_print_line(3U, "120s WINDOW");
            ESP_LOGI(TAG, "FSM -> SETUP_PROVISION (%s)", ctx->device_name);
            break;

        case SL_STATE_BLE_SYNC:
            zeroize_pin_buffer(ctx);
            ctx->adv_active = false;
            sl_hal_led_set(true, false);
            sl_hal_oled_print_line(0U, "BLE CONNECTED");
            sl_hal_oled_print_line(1U, "SYNCING...");
            sl_hal_oled_print_line(2U, ctx->device_name);
            sl_hal_oled_print_line(3U, "");
            app_ble_bridge_sync_telemetry(ctx, 0U);
            ESP_LOGI(TAG, "FSM -> BLE_SYNC");
            break;

        default:
            zeroize_pin_buffer(ctx);
            ctx->state = SL_STATE_SLEEP;
            break;
    }
}

/* Monitor Reed Switch for forced opening while bolt is locked */
static void check_forced_door_open(sl_fsm_ctx_t *ctx)
{
    if (ctx->bolt_unlocked) {
        return;
    }

    const bool closed = sl_hal_door_is_closed();
    if (ctx->prev_door_closed && (!closed) && (!ctx->forced_alarm_latched)) {
        ctx->forced_alarm_latched = true;
        uint32_t now_utc          = 0U;
        (void)sl_hal_rtc_get_utc(&now_utc);
        const uint16_t batt_mv    = sl_hal_battery_read_mv();
        const uint8_t  short_id[SL_PIN_SHORT_ID_SIZE] = {
            (uint8_t)(batt_mv & 0xFFU),
            (uint8_t)((batt_mv >> 8U) & 0xFFU),
            0x00U,
            0x00U
        };
        (void)sl_audit_log_append(ctx->storage, now_utc, SL_LOG_EVT_DOOR_FORCED_OPEN,
                                  0x01U, short_id);
        sl_hal_oled_print_line(0U, "ALERT: FORCED!");
        sl_hal_led_set(false, true);
        sl_hal_buzzer_beep(150U, 4U);
        ESP_LOGE(TAG, "SECURITY ALERT: DOOR_FORCED_OPEN (0x09) logged!");
    } else if (closed) {
        ctx->forced_alarm_latched = false;
    } else {
        /* Keep latched until door closes */
    }
    ctx->prev_door_closed = closed;
}

/* Execute PIN verification inside SL_STATE_VERIFY */
static void handle_verify_state(sl_fsm_ctx_t *ctx, uint64_t now_mono_ms)
{
    uint32_t now_utc = 0U;
    check_rtc_integrity(ctx, &now_utc);

    sl_pin_verify_result_t res;
    (void)memset(&res, 0, sizeof(res));
    sl_status_t st = SL_ERR_AUTH_FAIL;
    uint8_t     short_id[SL_PIN_SHORT_ID_SIZE] = {0U, 0U, 0U, 0U};

    if (ctx->pin_len == SL_MASTER_PIN_LEN) {
        st = sl_master_pin_verify(&ctx->pin_ctx, ctx->pin_buf, now_utc, &res);
        if (st == SL_OK) {
            (void)sl_audit_log_append(ctx->storage, now_utc,
                                      SL_LOG_EVT_MASTER_PIN_UNLOCK, 0x00U, NULL);
        }
    } else if (ctx->pin_len == SL_PIN_DIGITS_LEN) {
        compute_pin_short_id(&ctx->keys, ctx->pin_buf, ctx->pin_len, short_id);
        st = sl_pin_verify(&ctx->pin_ctx, ctx->pin_buf, now_utc, ctx->rtc_trusted, &res);
        if (st == SL_OK) {
            (void)sl_audit_log_append(ctx->storage, now_utc,
                                      SL_LOG_EVT_PIN_UNLOCK, 0x00U, short_id);
            if (ctx->rtc_trusted) {
                (void)ctx->storage->save_rtc_state(now_utc, true);
            }
        }
    } else {
        /* Invalid PIN length (no decoy prefix allowed): count toward progressive lockout */
        ctx->pin_ctx.failed_attempts = (uint8_t)(ctx->pin_ctx.failed_attempts + 1U);
        if (ctx->pin_ctx.failed_attempts >= ctx->pin_ctx.cfg.max_failed_tries) {
            const uint32_t dur = (ctx->pin_ctx.lockout_stage == 0U)
                                     ? ctx->pin_ctx.cfg.lockout_first_sec
                                     : ctx->pin_ctx.cfg.lockout_repeat_sec;
            ctx->pin_ctx.lockout_stage     = (ctx->pin_ctx.lockout_stage == 0U) ? 1U : 2U;
            ctx->pin_ctx.failed_attempts   = 0U;
            ctx->pin_ctx.lockout_until_utc = now_utc + dur;
            res.lockout_remaining_sec      = dur;
            st = SL_ERR_LOCKED_OUT;
        } else {
            st = SL_ERR_INVALID_ARG;
        }
    }

    /* Zeroize plaintext PIN digits immediately before leaving VERIFY */
    zeroize_pin_buffer(ctx);

    if (st == SL_OK) {
        ctx->lockout_expire_mono_ms = 0ULL;
        enter_state(ctx, SL_STATE_UNLOCK, now_mono_ms);
        return;
    }

    if (st == SL_ERR_LOCKED_OUT) {
        const uint32_t rem_sec = (res.lockout_remaining_sec > 0U)
                                     ? res.lockout_remaining_sec
                                     : ctx->pin_ctx.cfg.lockout_first_sec;
        (void)sl_audit_log_append(ctx->storage, now_utc, SL_LOG_EVT_PIN_FAIL,
                                  (uint8_t)(-st), short_id);
        (void)sl_audit_log_append(ctx->storage, now_utc, SL_LOG_EVT_LOCKOUT_TRIGGERED,
                                  ctx->pin_ctx.lockout_stage, NULL);
        ctx->lockout_expire_mono_ms = now_mono_ms + ((uint64_t)rem_sec * 1000ULL);
        enter_state(ctx, SL_STATE_LOCKOUT, now_mono_ms);
        return;
    }

    (void)sl_audit_log_append(ctx->storage, now_utc, SL_LOG_EVT_PIN_FAIL,
                              (uint8_t)(-st), short_id);

    const char *reason_txt = "INVALID PIN";
    if (st == SL_ERR_PIN_EXPIRED) {
        reason_txt = "PIN EXPIRED";
    } else if (st == SL_ERR_PIN_BLACKLISTED) {
        reason_txt = "PIN REVOKED";
    } else if (st == SL_ERR_REPLAY_DETECTED) {
        reason_txt = "OTP USED";
    } else if (st == SL_ERR_RTC_TAMPER) {
        reason_txt = "RTC ERR - BLE";
    } else if (st == SL_ERR_INVALID_ARG) {
        reason_txt = "NEED 6 OR 9 DIG";
    } else {
        /* Default INVALID PIN */
    }

    ESP_LOGW(TAG, "PIN verify failed (%s, st=%d, fails=%u/5).",
             reason_txt, (int)st, (unsigned)ctx->pin_ctx.failed_attempts);
    sl_hal_oled_print_line(0U, reason_txt);
    sl_hal_oled_print_line(1U, "");
    sl_hal_led_set(false, true);
    sl_hal_buzzer_beep(90U, 2U);
    vTaskDelay(pdMS_TO_TICKS(500U));
    enter_state(ctx, SL_STATE_INPUT, monotonic_ms());
}

/* Service background auto-relock while bolt is unlocked */
static bool tick_auto_relock(sl_fsm_ctx_t *ctx, uint64_t now_mono_ms, bool render_ui)
{
    if (!ctx->bolt_unlocked) {
        return true;
    }

    if (sl_hal_door_is_closed()) {
        if (ctx->door_closed_since_ms == 0ULL) {
            ctx->door_closed_since_ms = now_mono_ms;
        }
        const uint64_t elapsed = now_mono_ms - ctx->door_closed_since_ms;
        if (elapsed >= SL_FSM_AUTO_RELOCK_MS) {
            if (sl_hal_lock_lock() == ESP_OK) {
                ctx->bolt_unlocked    = false;
                ctx->prev_door_closed = true;
                sl_hal_led_set(false, false);
                sl_hal_buzzer_beep(60U, 1U);
                sl_hal_oled_print_line(0U, "LOCKED");
                app_ble_bridge_sync_telemetry(ctx, 0U);
                return true;
            }
            return false;
        }
        if (render_ui) {
            char msg[22];
            const uint32_t rem_s =
                (uint32_t)((SL_FSM_AUTO_RELOCK_MS - elapsed + 999ULL) / 1000ULL);
            (void)snprintf(msg, sizeof(msg), "RELOCK IN %lus", (unsigned long)rem_s);
            sl_hal_oled_print_line(1U, msg);
        }
    } else {
        ctx->door_closed_since_ms = 0ULL;
        if (render_ui) {
            sl_hal_oled_print_line(1U, "DOOR OPEN");
        }
    }
    return false;
}

sl_status_t sl_fsm_save_master_pin(const sl_storage_if_t *storage,
                                   const char pin_ascii[SL_MASTER_PIN_LEN])
{
    uint8_t salt[SL_PBKDF2_SALT_SIZE];
    uint8_t hash[SL_PBKDF2_HASH_SIZE];

    if ((storage == NULL) || (pin_ascii == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    sl_status_t st = sl_crypto_random_bytes(salt, sizeof(salt));
    if (st == SL_OK) {
        st = sl_crypto_pbkdf2_sha256((const uint8_t *)pin_ascii, SL_MASTER_PIN_LEN,
                                     salt, SL_PBKDF2_ITERATIONS, hash);
    }
    if (st == SL_OK) {
        st = storage->save_master_pin_hash(salt, hash);
    }

    mbedtls_platform_zeroize(salt, sizeof(salt));
    mbedtls_platform_zeroize(hash, sizeof(hash));
    return st;
}

sl_status_t sl_fsm_init(sl_fsm_ctx_t *ctx, const sl_storage_if_t *storage)
{
    if ((ctx == NULL) || (storage == NULL) || (storage->init == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    (void)memset(ctx, 0, sizeof(*ctx));
    ctx->storage          = storage;
    ctx->prev_door_closed = sl_hal_door_is_closed();

    sl_status_t st = storage->init();
    if (st != SL_OK) {
        ESP_LOGE(TAG, "Storage NVS init failed (%d).", (int)st);
        return st;
    }

#if CONFIG_SL_DEMO_MODE
    {
        uint32_t        rtc_utc   = 0U;
        const esp_err_t rtc_probe = sl_hal_rtc_get_utc(&rtc_utc);
        if ((rtc_probe == ESP_ERR_INVALID_STATE) ||
            ((rtc_probe == ESP_OK) && (rtc_utc < SL_RTC_MIN_VALID_UTC))) {
            uint32_t saved_utc     = 0U;
            bool     saved_trusted = false;
            uint32_t init_utc      = (SL_BUILD_EPOCH_UTC >= SL_RTC_MIN_VALID_UTC)
                                         ? (uint32_t)SL_BUILD_EPOCH_UTC
                                         : SL_FSM_FALLBACK_EPOCH_UTC;
            if ((storage->load_rtc_state(&saved_utc, &saved_trusted) == SL_OK) &&
                (saved_utc > init_utc)) {
                init_utc = saved_utc;
            }
            if (sl_hal_rtc_set_utc(init_utc) == ESP_OK) {
                (void)storage->save_rtc_state(init_utc, true);
                ESP_LOGW(TAG, "DEMO MODE: Auto-set DS3231 UTC=%lu (OSF cleared).",
                         (unsigned long)init_utc);
            }
        }
    }
#endif

    uint32_t boot_utc = 0U;
    check_rtc_integrity(ctx, &boot_utc);

    const bool setup_at_boot = sl_hal_setup_btn_pressed();
    uint8_t    seed[SL_KEY_SIZE_32B];
    (void)memset(seed, 0, sizeof(seed));

    if (setup_at_boot) {
        ESP_LOGW(TAG, "Setup button pressed at boot -> clearing credentials for pairing.");
        (void)storage->wipe_all_credentials();
    }

    if (storage->load_master_seed(seed, &ctx->device_id) == SL_OK) {
        ctx->provisioned = true;
    } else {
#if CONFIG_SL_DEMO_MODE
        if (!setup_at_boot) {
            (void)memcpy(seed, s_demo_master_seed, SL_KEY_SIZE_32B);
            ctx->device_id = s_demo_device_id;
            if (storage->save_master_seed(seed, ctx->device_id) == SL_OK) {
                ctx->provisioned = true;
                ESP_LOGW(TAG,
                         "DEMO MODE: Seeded NVS with Vector-01 seed (device_id=0x%08lX).",
                         (unsigned long)ctx->device_id);
            }
        }
#endif
        if (!ctx->provisioned) {
            uint8_t bt_mac[6] = {0U};
            (void)esp_read_mac(bt_mac, ESP_MAC_BT);
            ctx->device_id = ((uint32_t)bt_mac[2] << 24U) |
                             ((uint32_t)bt_mac[3] << 16U) |
                             ((uint32_t)bt_mac[4] << 8U) |
                             (uint32_t)bt_mac[5];
        }
    }

    if (ctx->provisioned) {
        st = sl_crypto_derive_keys(seed, ctx->device_id, &ctx->keys);
        mbedtls_platform_zeroize(seed, sizeof(seed));
        if (st != SL_OK) {
            ESP_LOGE(TAG, "Key derivation failed (%d).", (int)st);
            return st;
        }

        uint8_t salt[SL_PBKDF2_SALT_SIZE];
        uint8_t hash[SL_PBKDF2_HASH_SIZE];
        if (storage->load_master_pin_hash(salt, hash) != SL_OK) {
            static const char k_default_mpin[SL_MASTER_PIN_LEN] = {'1', '2', '3', '4', '5', '6'};
            st = sl_fsm_save_master_pin(storage, k_default_mpin);
            if (st == SL_OK) {
                ESP_LOGW(TAG, "Initialized default 6-digit Master PIN '123456'.");
            }
        }
        mbedtls_platform_zeroize(salt, sizeof(salt));
        mbedtls_platform_zeroize(hash, sizeof(hash));
    } else {
        mbedtls_platform_zeroize(seed, sizeof(seed));
    }

    format_device_name(ctx->device_id, ctx->device_name);

    const sl_pin_config_t pin_cfg = {
        .device_id          = ctx->device_id,
        .max_failed_tries   = 5U,
        .lockout_first_sec  = 60U,
        .lockout_repeat_sec = 300U,
    };
    st = sl_pin_init(&ctx->pin_ctx, &pin_cfg, &ctx->keys, storage);
    if (st != SL_OK) {
        return st;
    }

    const bool initial_setup = (!ctx->provisioned) || setup_at_boot;
    st = app_ble_bridge_init(ctx, initial_setup);
    if (st != SL_OK) {
        return st;
    }
    if (setup_at_boot) {
        (void)sl_ble_gatt_clear_bonds();
    }

    const uint64_t now_ms   = monotonic_ms();
    ctx->last_watermark_ms  = now_ms;
    ctx->setup_hold_armed   = setup_at_boot;

    if (initial_setup) {
        enter_state(ctx, SL_STATE_SETUP_PROVISION, now_ms);
    } else {
        enter_state(ctx, SL_STATE_INPUT, now_ms);
    }
    return SL_OK;
}

void sl_fsm_step(sl_fsm_ctx_t *ctx, uint64_t now_mono_ms)
{
    if (ctx == NULL) {
        return;
    }

    check_forced_door_open(ctx);

    if (ctx->pending_rtc_synced) {
        ctx->pending_rtc_synced = false;
        uint32_t utc = 0U;
        check_rtc_integrity(ctx, &utc);
        ctx->last_watermark_ms = now_mono_ms;
    }

    /* Hourly NVS RTC monotonic watermark update while awake */
    if ((now_mono_ms - ctx->last_watermark_ms) >= SL_FSM_RTC_WATERMARK_MS) {
        ctx->last_watermark_ms = now_mono_ms;
        uint32_t utc = 0U;
        if (ctx->rtc_trusted && (sl_hal_rtc_get_utc(&utc) == ESP_OK) &&
            (utc >= SL_RTC_MIN_VALID_UTC)) {
            (void)ctx->storage->save_rtc_state(utc, true);
        }
    }

    /* Setup button 3-second hold monitor (ignored until released after prior trigger) */
    const bool setup_pressed = sl_hal_setup_btn_pressed();
    if (!setup_pressed) {
        ctx->setup_hold_armed     = false;
        ctx->setup_press_since_ms = 0ULL;
    } else if (!ctx->setup_hold_armed) {
        if (ctx->setup_press_since_ms == 0ULL) {
            ctx->setup_press_since_ms = now_mono_ms;
        } else if ((now_mono_ms - ctx->setup_press_since_ms) >= SL_FSM_SETUP_HOLD_MS) {
            ctx->setup_hold_armed = true;
            ESP_LOGW(TAG, "Setup button held >= 3s -> wiping credentials & entering SETUP.");
            (void)ctx->storage->wipe_all_credentials();
            (void)sl_ble_gatt_clear_bonds();
            mbedtls_platform_zeroize(&ctx->keys, sizeof(ctx->keys));
            sl_pin_reset_lockout(&ctx->pin_ctx);
            ctx->provisioned = false;
            sl_hal_buzzer_beep(80U, 2U);
            enter_state(ctx, SL_STATE_SETUP_PROVISION, now_mono_ms);
            return;
        } else {
            /* Waiting for 3s threshold */
        }
    } else {
        /* Wait for user to release Setup button */
    }

    switch (ctx->state) {
        case SL_STATE_SLEEP: {
#if CONFIG_SL_ENABLE_DEEP_SLEEP
            sl_hal_enter_deep_sleep();
#else
            const char key = sl_hal_keypad_get_key();
            if (ctx->ble_ctx.connected) {
                enter_state(ctx, SL_STATE_BLE_SYNC, now_mono_ms);
            } else if ((key != '\0') || (setup_pressed && (!ctx->setup_hold_armed))) {
                sl_hal_buzzer_beep(30U, 1U);
                enter_state(ctx, SL_STATE_INPUT, now_mono_ms);
            } else {
                /* Idle wait in debug-friendly light sleep */
            }
#endif
            break;
        }

        case SL_STATE_INPUT: {
            if (ctx->pending_ble_unlock) {
                ctx->pending_ble_unlock = false;
                enter_state(ctx, SL_STATE_UNLOCK, now_mono_ms);
                break;
            }
            if (ctx->ble_ctx.connected) {
                enter_state(ctx, SL_STATE_BLE_SYNC, now_mono_ms);
                break;
            }
            if (ctx->adv_active &&
                ((now_mono_ms - ctx->adv_start_ms) >= SL_FSM_BLE_ADV_WINDOW_MS)) {
                (void)sl_ble_gatt_stop_adv();
                ctx->adv_active = false;
            }

            const char key = sl_hal_keypad_get_key();
            if (key != '\0') {
                ctx->last_key_ms = now_mono_ms;
                sl_hal_buzzer_beep(35U, 1U);
                if ((key >= '0') && (key <= '9')) {
                    if (ctx->pin_len < SL_PIN_DIGITS_LEN) {
                        ctx->pin_buf[ctx->pin_len] = key;
                        ctx->pin_len = (uint8_t)(ctx->pin_len + 1U);
                    }
                    render_input_screen(ctx);
                } else if (key == '*') {
                    zeroize_pin_buffer(ctx);
                    render_input_screen(ctx);
                } else if (key == '#') {
                    if (ctx->pin_len > 0U) {
                        enter_state(ctx, SL_STATE_VERIFY, now_mono_ms);
                    }
                } else {
                    /* Ignore unmapped keys */
                }
            } else if ((ctx->pin_len > 0U) &&
                       ((now_mono_ms - ctx->last_key_ms) >= SL_FSM_INPUT_TIMEOUT_MS)) {
                zeroize_pin_buffer(ctx);
                render_input_screen(ctx);
            } else if ((!ctx->adv_active) && (!ctx->bolt_unlocked) &&
                       ((now_mono_ms - ctx->last_key_ms) >= SL_FSM_INPUT_TIMEOUT_MS)) {
                enter_state(ctx, SL_STATE_SLEEP, now_mono_ms);
            } else if ((now_mono_ms - ctx->last_ui_tick_ms) >= 1000ULL) {
                ctx->last_ui_tick_ms = now_mono_ms;
                render_input_screen(ctx);
            } else {
                /* Keep collecting digits */
            }
            break;
        }

        case SL_STATE_VERIFY:
            handle_verify_state(ctx, now_mono_ms);
            break;

        case SL_STATE_UNLOCK: {
            if (ctx->ble_ctx.connected) {
                enter_state(ctx, SL_STATE_BLE_SYNC, now_mono_ms);
                break;
            }
            const bool ui_tick = ((now_mono_ms - ctx->last_ui_tick_ms) >= 250ULL);
            if (ui_tick) {
                ctx->last_ui_tick_ms = now_mono_ms;
            }
            if (tick_auto_relock(ctx, now_mono_ms, ui_tick)) {
                if (ctx->adv_active) {
                    enter_state(ctx, SL_STATE_INPUT, now_mono_ms);
                } else {
                    enter_state(ctx, SL_STATE_SLEEP, now_mono_ms);
                }
            }
            break;
        }

        case SL_STATE_LOCKOUT: {
            if (ctx->ble_ctx.connected) {
                enter_state(ctx, SL_STATE_BLE_SYNC, now_mono_ms);
                break;
            }
            if (now_mono_ms >= ctx->lockout_expire_mono_ms) {
                ctx->pin_ctx.lockout_until_utc = 0U;
                ctx->pin_ctx.failed_attempts   = 0U;
                enter_state(ctx, SL_STATE_INPUT, now_mono_ms);
                break;
            }
            if ((now_mono_ms - ctx->last_ui_tick_ms) >= 500ULL) {
                ctx->last_ui_tick_ms = now_mono_ms;
                const uint32_t rem_s =
                    (uint32_t)((ctx->lockout_expire_mono_ms - now_mono_ms + 999ULL) / 1000ULL);
                char line1[22];
                (void)snprintf(line1, sizeof(line1), "WAIT %lus", (unsigned long)rem_s);
                sl_hal_oled_print_line(1U, line1);
                sl_hal_led_set(false, ((rem_s % 2U) == 0U));
            }
            break;
        }

        case SL_STATE_SETUP_PROVISION: {
            if (ctx->pending_provision_done) {
                ctx->pending_provision_done = false;
                ctx->adv_active             = false;
                sl_hal_buzzer_beep(120U, 1U);
                if (ctx->ble_ctx.connected) {
                    enter_state(ctx, SL_STATE_BLE_SYNC, now_mono_ms);
                } else {
                    enter_state(ctx, SL_STATE_INPUT, now_mono_ms);
                }
                break;
            }
            if ((!ctx->ble_ctx.connected) &&
                ((now_mono_ms - ctx->state_enter_ms) >= SL_FSM_SETUP_TIMEOUT_MS)) {
                ESP_LOGW(TAG, "SETUP_PROVISION 120s timeout.");
                enter_state(ctx, SL_STATE_SLEEP, now_mono_ms);
                break;
            }
            if ((now_mono_ms - ctx->last_ui_tick_ms) >= 400ULL) {
                ctx->last_ui_tick_ms = now_mono_ms;
                const bool blink = (((now_mono_ms / 400ULL) % 2ULL) == 0ULL);
                sl_hal_led_set(blink, !blink);
            }
            break;
        }

        case SL_STATE_BLE_SYNC: {
            if (ctx->bolt_unlocked) {
                (void)tick_auto_relock(ctx, now_mono_ms, false);
            }
            if (ctx->pending_ble_unlock) {
                ctx->pending_ble_unlock = false;
                enter_state(ctx, SL_STATE_UNLOCK, now_mono_ms);
                break;
            }
            if (!ctx->ble_ctx.connected) {
                if (ctx->pending_ble_unpair) {
                    ctx->pending_ble_unpair = false;
                    enter_state(ctx, SL_STATE_SETUP_PROVISION, now_mono_ms);
                } else if ((ctx->lockout_expire_mono_ms > 0ULL) &&
                           (now_mono_ms < ctx->lockout_expire_mono_ms)) {
                    enter_state(ctx, SL_STATE_LOCKOUT, now_mono_ms);
                } else {
                    enter_state(ctx, SL_STATE_INPUT, now_mono_ms);
                }
                break;
            }
            if ((now_mono_ms - ctx->last_ui_tick_ms) >= 1000ULL) {
                ctx->last_ui_tick_ms = now_mono_ms;
                app_ble_bridge_sync_telemetry(ctx, 0U);
            }
            break;
        }

        default:
            zeroize_pin_buffer(ctx);
            if (ctx->bolt_unlocked) {
                (void)sl_hal_lock_lock();
                ctx->bolt_unlocked = false;
            }
            enter_state(ctx, SL_STATE_SLEEP, now_mono_ms);
            break;
    }
}

sl_fsm_state_t sl_fsm_get_state(const sl_fsm_ctx_t *ctx)
{
    if (ctx == NULL) {
        return SL_STATE_SLEEP;
    }
    return ctx->state;
}
