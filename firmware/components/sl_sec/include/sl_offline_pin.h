/**
 * @file sl_offline_pin.h
 * @brief Offline Time-PIN (Tweak-StartHour Feistel 30-bit Cycle-Walking, V=1) & Master PIN verification.
 *
 * @note Implements two-phase verification (Phase 1 NVS B -> U -> W lookup in <1 ms; Phase 2
 *       24-hour backward trial decryption in <2 ms with delta=-1 at minute >= 58), progressive
 *       keypad lockout (60s -> 300s after 5 failed attempts), DS3231 RTC tamper enforcement
 *       (rollback / 365-day jump / OSF), and 6-digit Master PIN PBKDF2-HMAC-SHA256 verification.
 * @note MISRA-C:2012 static allocation: callers own the `sl_pin_ctx_t` struct memory.
 */

#ifndef SL_OFFLINE_PIN_H
#define SL_OFFLINE_PIN_H

#include "sl_storage.h"
#include "sl_types.h"

/**
 * @brief Configuration parameters for Offline PIN and lockout behavior.
 */
typedef struct {
    uint32_t device_id;          /**< 32-bit lock ID bound into Feistel Tweak K_T. */
    uint8_t  max_failed_tries;   /**< Consecutive failures before lockout (default: 5). */
    uint32_t lockout_first_sec;  /**< First lockout duration in seconds (default: 60). */
    uint32_t lockout_repeat_sec; /**< Subsequent lockout duration in seconds (default: 300). */
} sl_pin_config_t;

/**
 * @brief Detailed outcome returned by `sl_pin_verify()` and `sl_master_pin_verify()`.
 */
typedef struct {
    sl_pin_type_t pin_type;              /**< Resolved PIN type (Duration, One-time, Permanent). */
    uint32_t      start_hour_utc;        /**< Matched StartHour T (0 if Phase 1 hit or Master PIN). */
    uint32_t      end_hour_utc;          /**< Expiry UTC hour, or 0xFFFFFFFFU for Permanent. */
    bool          newly_activated;       /**< `true` if activated in Phase 2 and written to W/U. */
    uint32_t      lockout_remaining_sec; /**< Remaining lockout seconds (> 0 on `SL_ERR_LOCKED_OUT`). */
} sl_pin_verify_result_t;

/**
 * @brief Caller-allocated context for Offline PIN and Master PIN verification.
 */
typedef struct {
    sl_pin_config_t        cfg;               /**< Active lock ID and lockout configuration. */
    const sl_keyset_t     *keys;              /**< Borrowed pointer to derived `sl_keyset_t`. */
    const sl_storage_if_t *storage;           /**< Borrowed pointer to storage backend vtable. */
    uint8_t                failed_attempts;   /**< Consecutive failed PIN entry counter. */
    uint8_t                lockout_stage;     /**< Progressive lockout stage (0=none, 1=60s, 2=300s). */
    uint32_t               lockout_until_utc; /**< UTC timestamp (sec) when active lockout expires. */
    bool                   initialized;       /**< `true` after successful `sl_pin_init()`. */
} sl_pin_ctx_t;

/**
 * @brief Initialize an Offline PIN verification context using caller-allocated memory.
 *
 * @param[out] ctx      Caller-allocated `sl_pin_ctx_t` instance to initialize.
 * @param[in]  cfg      Lock ID and progressive lockout configuration (copied into `ctx`).
 * @param[in]  keys     Pointer to active derived keyset (must outlive `ctx`).
 * @param[in]  storage  Pointer to initialized storage vtable (must outlive `ctx`).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` if any pointer is NULL or `cfg->max_failed_tries == 0`.
 */
sl_status_t sl_pin_init(sl_pin_ctx_t *ctx,
                        const sl_pin_config_t *cfg,
                        const sl_keyset_t *keys,
                        const sl_storage_if_t *storage);

/**
 * @brief Verify a 9-digit Offline Time-PIN (Phase 1 NVS lookup + Phase 2 Feistel 24h scan).
 *
 * Enforces progressive lockout (60s -> 300s) before checking PINs. When `rtc_trusted == false`,
 * Duration and One-time PINs are rejected and Phase 2 is disabled (`SL_ERR_RTC_TAMPER`), while
 * previously activated Permanent PINs in Whitelist W remain permitted.
 *
 * @param[in,out] ctx          Initialized `sl_pin_ctx_t` context (updates lockout counters).
 * @param[in]     pin_digits   9 ASCII digit characters `'0'..'9'` (no NUL terminator required).
 * @param[in]     now_utc_sec  Current Unix UTC timestamp in seconds from DS3231 RTC.
 * @param[in]     rtc_trusted  `true` if DS3231 passed OSF and monotonic checks; `false` on tamper.
 * @param[out]    out_result   Optional pointer (may be NULL) receiving verification metadata.
 *
 * @return `SL_OK` on valid unlock;
 *         `SL_ERR_LOCKED_OUT` if keypad is currently locked out;
 *         `SL_ERR_PIN_BLACKLISTED` if PIN is in Blacklist B;
 *         `SL_ERR_REPLAY_DETECTED` if One-time PIN was already used;
 *         `SL_ERR_PIN_EXPIRED` if Duration PIN entered after expiry (`delta >= d`);
 *         `SL_ERR_RTC_TAMPER` if `rtc_trusted == false` and no Permanent match in W;
 *         `SL_ERR_AUTH_FAIL` if PIN does not match any valid policy;
 *         `SL_ERR_STORAGE_FULL` / `SL_ERR_STORAGE_IO` / `SL_ERR_INVALID_ARG` on errors.
 */
sl_status_t sl_pin_verify(sl_pin_ctx_t *ctx,
                          const char pin_digits[SL_PIN_DIGITS_LEN],
                          uint32_t now_utc_sec,
                          bool rtc_trusted,
                          sl_pin_verify_result_t *out_result);

/**
 * @brief Verify the fixed 6-digit Master PIN via PBKDF2-HMAC-SHA256 (10,000 iterations).
 *
 * Shares the progressive lockout state in `ctx` and continues operating even when
 * `rtc_trusted == false` (emergency owner access).
 *
 * @param[in,out] ctx          Initialized `sl_pin_ctx_t` context.
 * @param[in]     pin_digits   6 ASCII digit characters `'0'..'9'`.
 * @param[in]     now_utc_sec  Current UTC timestamp in seconds (used for lockout evaluation).
 * @param[out]    out_result   Optional pointer (may be NULL) receiving lockout/result metadata.
 *
 * @return `SL_OK` on match (resets failure counters); `SL_ERR_LOCKED_OUT` if locked out;
 *         `SL_ERR_AUTH_FAIL` on mismatch; `SL_ERR_INVALID_ARG` / `SL_ERR_STORAGE_IO` on error.
 */
sl_status_t sl_master_pin_verify(sl_pin_ctx_t *ctx,
                                 const char pin_digits[SL_MASTER_PIN_LEN],
                                 uint32_t now_utc_sec,
                                 sl_pin_verify_result_t *out_result);

/**
 * @brief Revoke an Offline Time-PIN by adding its 8-byte hash to Blacklist B.
 *
 * @param[in,out] ctx              Initialized `sl_pin_ctx_t` context.
 * @param[in]     pin_hash         8-byte PIN hash (`SHA-256(K_PIN || uint32_BE(C))[0..7]`).
 * @param[in]     expire_hour_utc  UTC hour after which the blacklist entry may be pruned.
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_FULL`, `SL_ERR_STORAGE_IO`, or `SL_ERR_INVALID_ARG`.
 */
sl_status_t sl_pin_revoke(sl_pin_ctx_t *ctx,
                          const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                          uint32_t expire_hour_utc);

/**
 * @brief Clear failed attempt and lockout counters (e.g., after authenticated Owner BLE unlock).
 *
 * @param[in,out] ctx  Initialized `sl_pin_ctx_t` context (no-op if NULL).
 */
void sl_pin_reset_lockout(sl_pin_ctx_t *ctx);

/**
 * @brief Zeroize sensitive context fields and mark `ctx` uninitialized.
 *
 * @param[in,out] ctx  `sl_pin_ctx_t` context to deinitialize (no-op if NULL).
 */
void sl_pin_deinit(sl_pin_ctx_t *ctx);

#endif /* SL_OFFLINE_PIN_H */
