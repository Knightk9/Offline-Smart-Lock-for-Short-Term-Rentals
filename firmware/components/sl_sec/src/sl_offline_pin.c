/**
 * @file sl_offline_pin.c
 * @brief Offline Time-PIN (Tweak-StartHour Feistel 30-bit Cycle-Walking, V=1) and Master PIN verifier.
 *
 * @note Implements:
 *       - Two-phase verification: Phase 1 NVS lookup (`B -> U -> W`, <1 ms) and Phase 2
 *         24-hour backward trial decryption (`delta = 0..23`, plus `delta = -1` at minute >= 58).
 *       - Exact 17-bit AuthTag (`((h[0] << 16) | (h[1] << 8) | h[2]) & 0x1FFFFU`).
 *       - PinHash_8B (`SHA-256(K_PIN || uint32_BE(C))[0..7]`).
 *       - Anti-RTC tamper protection (OSF/rollback/>365-day jump disables Duration/One-time/Phase 2
 *         while preserving activated Permanent PINs in Whitelist W and 6-digit Master PIN).
 *       - Progressive keypad lockout (5 failures -> 60s, subsequent 5 failures -> 300s).
 */

#include "sl_offline_pin.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/sha256.h"
#include "sl_crypto.h"
#include <string.h>

/** @brief Fixed 6-round balanced alternating 30-bit Feistel round count. */
#define SL_FEISTEL_ROUNDS (6U)

/** @brief 15-bit half-block mask for 30-bit Feistel state (`0x7FFF`). */
#define SL_FEISTEL_HALF_MASK (0x7FFFU)

/** @brief Bit width of one half of the 30-bit Feistel state. */
#define SL_FEISTEL_HALF_BITS (15U)

/** @brief Uniform decimal space upper bound (`10^9`) for Cycle-Walking. */
#define SL_PIN_DOMAIN_LIMIT (1000000000U)

/** @brief 17-bit AuthTag bitmask (`0x1FFFF`). */
#define SL_AUTH_TAG_MASK (0x1FFFFU)

/** @brief Maximum allowed Duration PIN lifetime in hours (28 days). */
#define SL_DURATION_MAX_HOURS (672U)

/** @brief Number of hours in the Offline Time-PIN activation window. */
#define SL_ACTIVATION_WINDOW_HOURS (24U)

/** @brief Minute threshold (`>= 58`) enabling the `delta = -1` forward skew check. */
#define SL_CLOCK_SKEW_MINUTE_THRESHOLD (58U)

/**
 * @brief Serialize an unsigned 32-bit integer into 4 bytes in Big-Endian order.
 *
 * @param[in]  val      32-bit unsigned integer value.
 * @param[out] out_buf  4-byte destination buffer.
 */
static void store_be32(uint32_t val, uint8_t out_buf[4])
{
    out_buf[0] = (uint8_t)((val >> 24U) & 0xFFU);
    out_buf[1] = (uint8_t)((val >> 16U) & 0xFFU);
    out_buf[2] = (uint8_t)((val >> 8U) & 0xFFU);
    out_buf[3] = (uint8_t)(val & 0xFFU);
}

/**
 * @brief Serialize an unsigned 16-bit integer into 2 bytes in Big-Endian order.
 *
 * @param[in]  val      16-bit unsigned integer value.
 * @param[out] out_buf  2-byte destination buffer.
 */
static void store_be16(uint16_t val, uint8_t out_buf[2])
{
    out_buf[0] = (uint8_t)(((uint32_t)val >> 8U) & 0xFFU);
    out_buf[1] = (uint8_t)((uint32_t)val & 0xFFU);
}

/**
 * @brief Parse and validate a fixed-length ASCII decimal PIN string (`'0'..'9'`).
 *
 * @param[in]  digits   Character buffer of length `len`.
 * @param[in]  len      Exact expected digit count (`SL_PIN_DIGITS_LEN` or `SL_MASTER_PIN_LEN`).
 * @param[out] out_val  Optional pointer receiving parsed unsigned integer value (may be NULL).
 *
 * @return `SL_OK` if all characters are ASCII digits `'0'..'9'`; `SL_ERR_INVALID_ARG` otherwise.
 */
static sl_status_t parse_ascii_digits(const char *digits, size_t len, uint32_t *out_val)
{
    sl_status_t status = SL_OK;

    if ((digits == NULL) || (len == 0U))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        uint32_t acc = 0U;

        for (size_t i = 0U; i < len; ++i)
        {
            const char ch = digits[i];
            if ((ch < '0') || (ch > '9'))
            {
                status = SL_ERR_INVALID_ARG;
                break;
            }
            const uint32_t digit = (uint32_t)((uint8_t)ch) - (uint32_t)((uint8_t)'0');
            acc = (acc * 10U) + digit;
        }

        if ((status == SL_OK) && (out_val != NULL))
        {
            *out_val = acc;
        }
    }

    return status;
}

/**
 * @brief Compute 8-byte non-reversible storage hash `SHA-256(K_PIN || uint32_BE(C))[0..7]`.
 *
 * @param[in]  k_pin     32-byte root PIN key.
 * @param[in]  pin_val   Numeric 9-digit PIN value `C` in `[0, 999999999]`.
 * @param[out] out_hash  8-byte destination buffer receiving `PinHash_8B`.
 *
 * @return `SL_OK` on success; `SL_ERR_CRYPTO_FAIL` on SHA-256 error.
 */
static sl_status_t compute_pin_hash_8b(const uint8_t k_pin[SL_KEY_SIZE_32B],
                                       uint32_t pin_val,
                                       uint8_t out_hash[SL_PIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;
    uint8_t input[SL_KEY_SIZE_32B + 4U];
    uint8_t digest[SL_KEY_SIZE_32B];

    (void)memcpy(input, k_pin, SL_KEY_SIZE_32B);
    store_be32(pin_val, &input[SL_KEY_SIZE_32B]);

    if (mbedtls_sha256(input, sizeof(input), digest, 0) != 0)
    {
        status = SL_ERR_CRYPTO_FAIL;
    }
    else
    {
        (void)memcpy(out_hash, digest, SL_PIN_HASH_SIZE);
    }

    mbedtls_platform_zeroize(input, sizeof(input));
    mbedtls_platform_zeroize(digest, sizeof(digest));

    return status;
}

/**
 * @brief Derive per-StartHour Feistel tweak key `K_T = HMAC-SHA256(K_PIN, "PIN_TWEAK" || BE32(dev) || BE32(T))`.
 *
 * @param[in]  k_pin           32-byte root PIN key.
 * @param[in]  device_id       32-bit lock device identifier.
 * @param[in]  start_hour_utc  Candidate start hour `T`.
 * @param[out] out_kt          32-byte output buffer receiving `K_T`.
 *
 * @return `SL_OK` on success; error status from `sl_crypto_hmac_sha256()` otherwise.
 */
static sl_status_t derive_pin_session_key(const uint8_t k_pin[SL_KEY_SIZE_32B],
                                          uint32_t device_id,
                                          uint32_t start_hour_utc,
                                          uint8_t out_kt[SL_KEY_SIZE_32B])
{
    static const uint8_t prefix[9] = {'P', 'I', 'N', '_', 'T', 'W', 'E', 'A', 'K'};
    uint8_t msg[9U + 4U + 4U];
    sl_status_t status;

    (void)memcpy(msg, prefix, sizeof(prefix));
    store_be32(device_id, &msg[9U]);
    store_be32(start_hour_utc, &msg[13U]);

    status = sl_crypto_hmac_sha256(k_pin, SL_KEY_SIZE_32B, msg, sizeof(msg), out_kt);
    mbedtls_platform_zeroize(msg, sizeof(msg));

    return status;
}

/**
 * @brief Compute expected 17-bit AuthTag `((H_auth[0] << 16) | (H_auth[1] << 8) | H_auth[2]) & 0x1FFFFU`.
 *
 * @param[in]  k_t             32-byte per-hour tweak key.
 * @param[in]  duration_hours  10-bit duration hours (`1..672` or `0`).
 * @param[in]  pin_type        2-bit policy type (`0, 1, 2`).
 * @param[out] out_tag         Pointer receiving 17-bit AuthTag integer.
 *
 * @return `SL_OK` on success; error status on HMAC failure.
 */
static sl_status_t compute_pin_auth_tag(const uint8_t k_t[SL_KEY_SIZE_32B],
                                        uint16_t duration_hours,
                                        uint8_t pin_type,
                                        uint32_t *out_tag)
{
    static const uint8_t prefix[4] = {'A', 'U', 'T', 'H'};
    uint8_t msg[4U + 2U + 1U];
    uint8_t h_auth[SL_KEY_SIZE_32B];
    sl_status_t status;

    (void)memcpy(msg, prefix, sizeof(prefix));
    store_be16(duration_hours, &msg[4U]);
    msg[6U] = pin_type;

    status = sl_crypto_hmac_sha256(k_t, SL_KEY_SIZE_32B, msg, sizeof(msg), h_auth);
    if (status == SL_OK)
    {
        *out_tag = (((uint32_t)h_auth[0] << 16U) | ((uint32_t)h_auth[1] << 8U) |
                    (uint32_t)h_auth[2]) &
                   SL_AUTH_TAG_MASK;
    }

    mbedtls_platform_zeroize(msg, sizeof(msg));
    mbedtls_platform_zeroize(h_auth, sizeof(h_auth));

    return status;
}

/**
 * @brief Evaluate the 15-bit Feistel round function `F(K_T, i, half_val)`.
 *
 * @param[in]  k_t        32-byte per-hour tweak key.
 * @param[in]  round_idx  Round index (`0..5`).
 * @param[in]  half_val   15-bit active branch input.
 * @param[out] out_mask   Pointer receiving 15-bit pseudorandom mask.
 *
 * @return `SL_OK` on success; error status on HMAC failure.
 */
static sl_status_t feistel_round_mask(const uint8_t k_t[SL_KEY_SIZE_32B],
                                      uint8_t round_idx,
                                      uint16_t half_val,
                                      uint16_t *out_mask)
{
    uint8_t msg[1U + 1U + 2U];
    uint8_t digest[SL_KEY_SIZE_32B];
    sl_status_t status;

    msg[0] = (uint8_t)'F';
    msg[1] = round_idx;
    store_be16((uint16_t)(half_val & SL_FEISTEL_HALF_MASK), &msg[2U]);

    status = sl_crypto_hmac_sha256(k_t, SL_KEY_SIZE_32B, msg, sizeof(msg), digest);
    if (status == SL_OK)
    {
        *out_mask = (uint16_t)((((uint32_t)digest[0] << 8U) | (uint32_t)digest[1]) &
                               SL_FEISTEL_HALF_MASK);
    }

    mbedtls_platform_zeroize(digest, sizeof(digest));

    return status;
}

/**
 * @brief Execute one inverse 6-round balanced alternating 30-bit Feistel pass (`i = 5 -> 0`).
 *
 * @param[in]  k_t      32-byte per-hour tweak key.
 * @param[in]  y30      30-bit ciphertext integer.
 * @param[out] out_x30  Pointer receiving recovered 30-bit block.
 *
 * @return `SL_OK` on success; error status if a round HMAC call fails.
 */
static sl_status_t feistel_30bit_decrypt_block(const uint8_t k_t[SL_KEY_SIZE_32B],
                                               uint32_t y30,
                                               uint32_t *out_x30)
{
    sl_status_t status = SL_OK;
    uint16_t left = (uint16_t)((y30 >> SL_FEISTEL_HALF_BITS) & SL_FEISTEL_HALF_MASK);
    uint16_t right = (uint16_t)(y30 & SL_FEISTEL_HALF_MASK);

    for (uint32_t step = 0U; (step < SL_FEISTEL_ROUNDS) && (status == SL_OK); ++step)
    {
        const uint8_t round_idx = (uint8_t)((SL_FEISTEL_ROUNDS - 1U) - step);
        uint16_t mask = 0U;

        if ((round_idx % 2U) == 0U)
        {
            status = feistel_round_mask(k_t, round_idx, right, &mask);
            if (status == SL_OK)
            {
                left = (uint16_t)(left ^ mask);
            }
        }
        else
        {
            status = feistel_round_mask(k_t, round_idx, left, &mask);
            if (status == SL_OK)
            {
                right = (uint16_t)(right ^ mask);
            }
        }
    }

    if (status == SL_OK)
    {
        *out_x30 = ((((uint32_t)left & SL_FEISTEL_HALF_MASK) << SL_FEISTEL_HALF_BITS) |
                    ((uint32_t)right & SL_FEISTEL_HALF_MASK));
    }

    return status;
}

/**
 * @brief Check whether decrypted `(duration_hours, pin_type)` satisfies frozen policy bounds.
 *
 * @param[in] duration_hours  Decoded 10-bit duration value.
 * @param[in] pin_type        Decoded 2-bit policy type.
 *
 * @return `true` if policy combination is valid, `false` otherwise.
 */
static bool is_valid_decoded_policy(uint16_t duration_hours, uint8_t pin_type)
{
    bool valid = false;

    switch (pin_type)
    {
        case (uint8_t)SL_PIN_TYPE_DURATION:
            valid = (duration_hours >= 1U) && (duration_hours <= SL_DURATION_MAX_HOURS);
            break;
        case (uint8_t)SL_PIN_TYPE_ONETIME:
        case (uint8_t)SL_PIN_TYPE_PERMANENT:
            valid = (duration_hours == 0U);
            break;
        default:
            valid = false;
            break;
    }

    return valid;
}

/**
 * @brief Attempt inverse Cycle-Walking decryption and 3-condition validation at one candidate `T`.
 *
 * @param[in]  ctx               Initialized `sl_pin_ctx_t` context.
 * @param[in]  pin_val           Numeric 9-digit PIN entered by the user.
 * @param[in]  candidate_t_hour  Candidate `StartHour_UTC` (`T`).
 * @param[in]  now_hour_utc      Current UTC hour (`floor(now_utc_sec / 3600)`).
 * @param[out] out_type          Resolved `sl_pin_type_t` on match or expiry.
 * @param[out] out_end_hour      Computed `end_hour_utc` (or `0xFFFFFFFFU` for Permanent).
 *
 * @return `SL_OK` if all 3 checks pass (`delta < d`);
 *         `SL_ERR_PIN_EXPIRED` if AuthTag & domain pass for Duration but `now_hour_utc >= T + d`;
 *         `SL_ERR_AUTH_FAIL` or `SL_ERR_CRYPTO_FAIL` otherwise.
 */
static sl_status_t try_decode_at_hour(const sl_pin_ctx_t *ctx,
                                      uint32_t pin_val,
                                      uint32_t candidate_t_hour,
                                      uint32_t now_hour_utc,
                                      sl_pin_type_t *out_type,
                                      uint32_t *out_end_hour)
{
    sl_status_t status = SL_ERR_AUTH_FAIL;
    uint8_t k_t[SL_KEY_SIZE_32B];

    (void)memset(k_t, 0, sizeof(k_t));
    if (derive_pin_session_key(ctx->keys->k_pin, ctx->cfg.device_id, candidate_t_hour, k_t) !=
        SL_OK)
    {
        status = SL_ERR_CRYPTO_FAIL;
    }
    else
    {
        uint32_t cur = pin_val;
        bool in_domain = false;
        sl_status_t crypto_st = SL_OK;

        for (uint32_t step = 0U;
             (step < SL_MAX_CYCLE_WALK_STEPS) && (!in_domain) && (crypto_st == SL_OK); ++step)
        {
            crypto_st = feistel_30bit_decrypt_block(k_t, cur, &cur);
            if ((crypto_st == SL_OK) && (cur < SL_PIN_DOMAIN_LIMIT))
            {
                in_domain = true;
            }
        }

        if (crypto_st != SL_OK)
        {
            status = SL_ERR_CRYPTO_FAIL;
        }
        else if (in_domain && (((cur >> 29U) & 0x01U) == 0U))
        {
            const uint16_t d_hours = (uint16_t)((cur >> 19U) & 0x3FFU);
            const uint8_t p_type = (uint8_t)((cur >> 17U) & 0x03U);
            const uint32_t rx_tag = cur & SL_AUTH_TAG_MASK;

            if (is_valid_decoded_policy(d_hours, p_type))
            {
                uint32_t exp_tag = 0U;
                if (compute_pin_auth_tag(k_t, d_hours, p_type, &exp_tag) != SL_OK)
                {
                    status = SL_ERR_CRYPTO_FAIL;
                }
                else
                {
                    uint8_t rx_be[4];
                    uint8_t exp_be[4];
                    store_be32(rx_tag, rx_be);
                    store_be32(exp_tag, exp_be);

                    if (sl_crypto_ct_equal(rx_be, exp_be, sizeof(rx_be)))
                    {
                        switch (p_type)
                        {
                            case (uint8_t)SL_PIN_TYPE_DURATION:
                            {
                                const uint32_t end_hour = candidate_t_hour + (uint32_t)d_hours;
                                *out_type = SL_PIN_TYPE_DURATION;
                                *out_end_hour = end_hour;
                                status = (now_hour_utc < end_hour) ? SL_OK : SL_ERR_PIN_EXPIRED;
                                break;
                            }
                            case (uint8_t)SL_PIN_TYPE_ONETIME:
                                *out_type = SL_PIN_TYPE_ONETIME;
                                *out_end_hour = candidate_t_hour + SL_ACTIVATION_WINDOW_HOURS;
                                status = SL_OK;
                                break;
                            case (uint8_t)SL_PIN_TYPE_PERMANENT:
                                *out_type = SL_PIN_TYPE_PERMANENT;
                                *out_end_hour = 0xFFFFFFFFU;
                                status = SL_OK;
                                break;
                            default:
                                status = SL_ERR_AUTH_FAIL;
                                break;
                        }
                    }
                }
            }
        }
        else
        {
            status = SL_ERR_AUTH_FAIL;
        }
    }

    mbedtls_platform_zeroize(k_t, sizeof(k_t));

    return status;
}

/**
 * @brief Evaluate active progressive lockout state before checking any PIN.
 *
 * @param[in,out] ctx          Initialized `sl_pin_ctx_t` context.
 * @param[in]     now_utc_sec  Current Unix UTC time in seconds.
 * @param[out]    out_result   Optional verification outcome buffer.
 *
 * @return `SL_ERR_LOCKED_OUT` if currently within active lockout period; `SL_OK` otherwise.
 */
static sl_status_t check_active_lockout(sl_pin_ctx_t *ctx,
                                        uint32_t now_utc_sec,
                                        sl_pin_verify_result_t *out_result)
{
    sl_status_t status = SL_OK;

    if (ctx->lockout_until_utc > 0U)
    {
        if (now_utc_sec < ctx->lockout_until_utc)
        {
            if (out_result != NULL)
            {
                out_result->lockout_remaining_sec = ctx->lockout_until_utc - now_utc_sec;
            }
            status = SL_ERR_LOCKED_OUT;
        }
        else
        {
            /* Cooldown elapsed; preserve lockout_stage >= 1 so repeat offense escalates to 300s */
            ctx->lockout_until_utc = 0U;
            ctx->failed_attempts = 0U;
        }
    }

    return status;
}

/**
 * @brief Increment consecutive failure counter and trigger progressive 60s -> 300s lockout.
 *
 * @param[in,out] ctx          Initialized `sl_pin_ctx_t` context.
 * @param[in]     now_utc_sec  Current Unix UTC time in seconds.
 * @param[out]    out_result   Optional result buffer updated with `lockout_remaining_sec`.
 *
 * @return `true` if lockout was just triggered (`SL_ERR_LOCKED_OUT`), `false` otherwise.
 */
static bool record_failed_attempt(sl_pin_ctx_t *ctx,
                                  uint32_t now_utc_sec,
                                  sl_pin_verify_result_t *out_result)
{
    bool triggered = false;

    ctx->failed_attempts = (uint8_t)(ctx->failed_attempts + 1U);
    if (ctx->failed_attempts >= ctx->cfg.max_failed_tries)
    {
        const uint32_t lock_dur = (ctx->lockout_stage == 0U) ? ctx->cfg.lockout_first_sec
                                                             : ctx->cfg.lockout_repeat_sec;
        ctx->lockout_stage = (ctx->lockout_stage == 0U) ? 1U : 2U;
        ctx->lockout_until_utc = now_utc_sec + lock_dur;
        ctx->failed_attempts = 0U;
        if (out_result != NULL)
        {
            out_result->lockout_remaining_sec = lock_dur;
        }
        triggered = true;
    }

    return triggered;
}

/**
 * @brief Evaluate combined DS3231 RTC trustworthiness (caller flag, persisted trust, monotonic & 365d checks).
 *
 * @param[in]  ctx                Initialized `sl_pin_ctx_t` context.
 * @param[in]  now_utc_sec        Current Unix UTC timestamp from DS3231.
 * @param[in]  caller_rtc_trusted Trust flag supplied by caller/HAL (`false` on OSF/I2C fault).
 * @param[out] out_trusted        Effective trust decision.
 */
static void evaluate_rtc_trust(const sl_pin_ctx_t *ctx,
                               uint32_t now_utc_sec,
                               bool caller_rtc_trusted,
                               bool *out_trusted)
{
    bool trusted = caller_rtc_trusted;
    uint32_t saved_utc = 0U;
    bool saved_trusted = true;
    const sl_status_t load_st = ctx->storage->load_rtc_state(&saved_utc, &saved_trusted);

    if (now_utc_sec < SL_RTC_MIN_VALID_UTC)
    {
        trusted = false;
    }

    if (load_st == SL_OK)
    {
        if (!saved_trusted)
        {
            trusted = false;
        }
        else if (now_utc_sec < saved_utc)
        {
            trusted = false;
        }
        else if ((now_utc_sec - saved_utc) > SL_RTC_MAX_FUTURE_JUMP_SEC)
        {
            trusted = false;
        }
        else
        {
            /* Monotonic timestamp within 365-day window */
        }

        if ((!trusted) && saved_trusted)
        {
            (void)ctx->storage->save_rtc_state(saved_utc, false);
        }
        else if (trusted && (now_utc_sec > saved_utc))
        {
            (void)ctx->storage->save_rtc_state(now_utc_sec, true);
        }
        else
        {
            /* Persisted RTC state already up to date */
        }
    }
    else
    {
        if (!trusted)
        {
            (void)ctx->storage->save_rtc_state(0U, false);
        }
        else
        {
            (void)ctx->storage->save_rtc_state(now_utc_sec, true);
        }
    }

    *out_trusted = trusted;
}

/**
 * @brief Run Phase 2 24-hour backward trial decryption and persist newly activated credentials.
 */
static sl_status_t verify_offline_pin_phase2(sl_pin_ctx_t *ctx,
                                             uint32_t pin_val,
                                             const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                             uint32_t now_utc_sec,
                                             sl_pin_verify_result_t *out_result)
{
    sl_status_t status = SL_ERR_AUTH_FAIL;
    const uint32_t now_hour_utc = now_utc_sec / 3600U;
    const uint32_t minute_in_hour = (now_utc_sec % 3600U) / 60U;
    const bool check_forward = (minute_in_hour >= SL_CLOCK_SKEW_MINUTE_THRESHOLD);
    const uint32_t total_trials =
        check_forward ? (SL_ACTIVATION_WINDOW_HOURS + 1U) : SL_ACTIVATION_WINDOW_HOURS;

    bool matched = false;
    bool saw_expired = false;
    bool io_error = false;
    sl_pin_type_t matched_type = SL_PIN_TYPE_DURATION;
    uint32_t matched_start_hour = 0U;
    uint32_t matched_end_hour = 0U;

    for (uint32_t idx = 0U; (idx < total_trials) && (!matched) && (!io_error); ++idx)
    {
        uint32_t candidate_t = 0U;
        bool valid_candidate = true;

        if (idx < SL_ACTIVATION_WINDOW_HOURS)
        {
            if (now_hour_utc < idx)
            {
                valid_candidate = false;
            }
            else
            {
                candidate_t = now_hour_utc - idx;
            }
        }
        else
        {
            /* Forward clock-skew compensation (delta = -1) when DS3231 minute >= 58 */
            candidate_t = now_hour_utc + 1U;
        }

        if (valid_candidate)
        {
            sl_pin_type_t dec_type = SL_PIN_TYPE_DURATION;
            uint32_t dec_end = 0U;
            const sl_status_t dec_st =
                try_decode_at_hour(ctx, pin_val, candidate_t, now_hour_utc, &dec_type, &dec_end);

            if (dec_st == SL_OK)
            {
                matched = true;
                matched_type = dec_type;
                matched_start_hour = candidate_t;
                matched_end_hour = dec_end;
            }
            else if (dec_st == SL_ERR_PIN_EXPIRED)
            {
                saw_expired = true;
            }
            else if (dec_st == SL_ERR_CRYPTO_FAIL)
            {
                io_error = true;
                status = SL_ERR_CRYPTO_FAIL;
            }
            else
            {
                /* Continue scanning remaining candidate hours */
            }
        }
    }

    if (matched)
    {
        sl_status_t persist_st = SL_OK;

        if (matched_type == SL_PIN_TYPE_ONETIME)
        {
            sl_used_otp_entry_t otp_entry;
            (void)memcpy(otp_entry.pin_hash, pin_hash, SL_PIN_HASH_SIZE);
            otp_entry.expire_hour_utc = matched_end_hour;
            persist_st = ctx->storage->otp_mark_used(&otp_entry);
        }
        else
        {
            sl_whitelist_entry_t wl_entry;
            (void)memset(&wl_entry, 0, sizeof(wl_entry));
            (void)memcpy(wl_entry.pin_hash, pin_hash, SL_PIN_HASH_SIZE);
            wl_entry.end_hour_utc = matched_end_hour;
            wl_entry.pin_type = (uint8_t)matched_type;
            persist_st = ctx->storage->wl_upsert(&wl_entry);
        }

        if (persist_st == SL_OK)
        {
            status = SL_OK;
            sl_pin_reset_lockout(ctx);
            if (out_result != NULL)
            {
                out_result->pin_type = matched_type;
                out_result->start_hour_utc = matched_start_hour;
                out_result->end_hour_utc = matched_end_hour;
                out_result->newly_activated = true;
            }
        }
        else
        {
            status = persist_st;
        }
    }
    else if (!io_error)
    {
        status = saw_expired ? SL_ERR_PIN_EXPIRED : SL_ERR_AUTH_FAIL;
    }
    else
    {
        /* Preserve SL_ERR_CRYPTO_FAIL */
    }

    return status;
}

/**
 * @brief Initialize an Offline PIN verification context using caller-allocated memory.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_offline_pin API */
sl_status_t sl_pin_init(sl_pin_ctx_t *ctx,
                        const sl_pin_config_t *cfg,
                        const sl_keyset_t *keys,
                        const sl_storage_if_t *storage)
{
    sl_status_t status = SL_OK;

    if ((ctx == NULL) || (cfg == NULL) || (keys == NULL) || (storage == NULL) ||
        (cfg->max_failed_tries == 0U))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        (void)memset(ctx, 0, sizeof(*ctx));
        ctx->cfg = *cfg;
        ctx->keys = keys;
        ctx->storage = storage;
        ctx->initialized = true;
    }

    return status;
}

/**
 * @brief Verify a 9-digit Offline Time-PIN (Phase 1 B -> U -> W lookup + Phase 2 Feistel 24h scan).
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_offline_pin API */
sl_status_t sl_pin_verify(sl_pin_ctx_t *ctx,
                          const char pin_digits[SL_PIN_DIGITS_LEN],
                          uint32_t now_utc_sec,
                          bool rtc_trusted,
                          sl_pin_verify_result_t *out_result)
{
    sl_status_t status = SL_OK;
    uint32_t pin_val = 0U;

    if (out_result != NULL)
    {
        (void)memset(out_result, 0, sizeof(*out_result));
    }

    if ((ctx == NULL) || (!ctx->initialized) || (ctx->keys == NULL) || (ctx->storage == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (parse_ascii_digits(pin_digits, SL_PIN_DIGITS_LEN, &pin_val) != SL_OK)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        status = check_active_lockout(ctx, now_utc_sec, out_result);
    }

    if (status == SL_OK)
    {
        uint8_t pin_hash[SL_PIN_HASH_SIZE];
        bool effective_trusted = false;
        const uint32_t now_hour_utc = now_utc_sec / 3600U;

        (void)memset(pin_hash, 0, sizeof(pin_hash));
        evaluate_rtc_trust(ctx, now_utc_sec, rtc_trusted, &effective_trusted);
        status = compute_pin_hash_8b(ctx->keys->k_pin, pin_val, pin_hash);

        if (status == SL_OK)
        {
            /* Phase 1 Step 1: Purge expired entries when RTC clock is trusted */
            if (effective_trusted)
            {
                if ((ctx->storage->wl_purge_expired(now_hour_utc) != SL_OK) ||
                    (ctx->storage->otp_purge_expired(now_hour_utc) != SL_OK))
                {
                    status = SL_ERR_STORAGE_IO;
                }
            }
        }

        if (status == SL_OK)
        {
            /* Phase 1 Step 2: Check Blacklist B -> Used OTP U -> Active Whitelist W */
            if (ctx->storage->bl_is_revoked(pin_hash))
            {
                status = SL_ERR_PIN_BLACKLISTED;
            }
            else if (ctx->storage->otp_is_used(pin_hash))
            {
                status = SL_ERR_REPLAY_DETECTED;
            }
            else
            {
                sl_whitelist_entry_t wl_entry;
                const sl_status_t find_st = ctx->storage->wl_find(pin_hash, &wl_entry);

                if (find_st == SL_OK)
                {
                    const bool is_perm = (wl_entry.pin_type == (uint8_t)SL_PIN_TYPE_PERMANENT) ||
                                         (wl_entry.end_hour_utc == 0xFFFFFFFFU);

                    if (is_perm)
                    {
                        status = SL_OK;
                        sl_pin_reset_lockout(ctx);
                        if (out_result != NULL)
                        {
                            out_result->pin_type = SL_PIN_TYPE_PERMANENT;
                            out_result->end_hour_utc = 0xFFFFFFFFU;
                            out_result->newly_activated = false;
                        }
                    }
                    else if (!effective_trusted)
                    {
                        /* Duration PINs are strictly prohibited during RTC tamper */
                        status = SL_ERR_RTC_TAMPER;
                    }
                    else if (now_hour_utc < wl_entry.end_hour_utc)
                    {
                        status = SL_OK;
                        sl_pin_reset_lockout(ctx);
                        if (out_result != NULL)
                        {
                            out_result->pin_type = (sl_pin_type_t)wl_entry.pin_type;
                            out_result->end_hour_utc = wl_entry.end_hour_utc;
                            out_result->newly_activated = false;
                        }
                    }
                    else
                    {
                        status = SL_ERR_PIN_EXPIRED;
                    }
                }
                else if (find_st == SL_ERR_STORAGE_IO)
                {
                    status = SL_ERR_STORAGE_IO;
                }
                else if (!effective_trusted)
                {
                    /* Phase 2 is disabled during RTC tamper */
                    status = SL_ERR_RTC_TAMPER;
                }
                else
                {
                    status = verify_offline_pin_phase2(ctx, pin_val, pin_hash, now_utc_sec,
                                                       out_result);
                }
            }
        }

        if ((status == SL_ERR_AUTH_FAIL) || (status == SL_ERR_PIN_EXPIRED) ||
            (status == SL_ERR_PIN_BLACKLISTED) || (status == SL_ERR_REPLAY_DETECTED))
        {
            if (record_failed_attempt(ctx, now_utc_sec, out_result))
            {
                status = SL_ERR_LOCKED_OUT;
            }
        }

        mbedtls_platform_zeroize(pin_hash, sizeof(pin_hash));
    }

    return status;
}

/**
 * @brief Verify the fixed 6-digit Master PIN via PBKDF2-HMAC-SHA256 (10,000 iterations).
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_offline_pin API */
sl_status_t sl_master_pin_verify(sl_pin_ctx_t *ctx,
                                 const char pin_digits[SL_MASTER_PIN_LEN],
                                 uint32_t now_utc_sec,
                                 sl_pin_verify_result_t *out_result)
{
    sl_status_t status = SL_OK;

    if (out_result != NULL)
    {
        (void)memset(out_result, 0, sizeof(*out_result));
    }

    if ((ctx == NULL) || (!ctx->initialized) || (ctx->storage == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (parse_ascii_digits(pin_digits, SL_MASTER_PIN_LEN, NULL) != SL_OK)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        status = check_active_lockout(ctx, now_utc_sec, out_result);
    }

    if (status == SL_OK)
    {
        uint8_t salt[SL_PBKDF2_SALT_SIZE];
        uint8_t expected_hash[SL_PBKDF2_HASH_SIZE];
        uint8_t computed_hash[SL_PBKDF2_HASH_SIZE];

        (void)memset(salt, 0, sizeof(salt));
        (void)memset(expected_hash, 0, sizeof(expected_hash));
        (void)memset(computed_hash, 0, sizeof(computed_hash));

        if (ctx->storage->load_master_pin_hash(salt, expected_hash) != SL_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else if (sl_crypto_pbkdf2_sha256((const uint8_t *)pin_digits, SL_MASTER_PIN_LEN, salt,
                                         SL_PBKDF2_ITERATIONS, computed_hash) != SL_OK)
        {
            status = SL_ERR_CRYPTO_FAIL;
        }
        else if (sl_crypto_ct_equal(computed_hash, expected_hash, SL_PBKDF2_HASH_SIZE))
        {
            status = SL_OK;
            sl_pin_reset_lockout(ctx);
        }
        else
        {
            status = SL_ERR_AUTH_FAIL;
            if (record_failed_attempt(ctx, now_utc_sec, out_result))
            {
                status = SL_ERR_LOCKED_OUT;
            }
        }

        mbedtls_platform_zeroize(salt, sizeof(salt));
        mbedtls_platform_zeroize(expected_hash, sizeof(expected_hash));
        mbedtls_platform_zeroize(computed_hash, sizeof(computed_hash));
    }

    return status;
}

/**
 * @brief Revoke an Offline Time-PIN by adding its 8-byte hash to Blacklist B.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_offline_pin API */
sl_status_t sl_pin_revoke(sl_pin_ctx_t *ctx,
                          const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                          uint32_t expire_hour_utc)
{
    sl_status_t status = SL_OK;

    if ((ctx == NULL) || (!ctx->initialized) || (ctx->storage == NULL) || (pin_hash == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        status = ctx->storage->bl_add(pin_hash, expire_hour_utc);
    }

    return status;
}

/**
 * @brief Clear failed attempt and lockout counters (e.g., after Owner BLE unlock).
 */
/* cppcheck-suppress staticFunction ; public sl_offline_pin API */
void sl_pin_reset_lockout(sl_pin_ctx_t *ctx)
{
    if (ctx != NULL)
    {
        ctx->failed_attempts = 0U;
        ctx->lockout_stage = 0U;
        ctx->lockout_until_utc = 0U;
    }
}

/**
 * @brief Zeroize sensitive context fields and mark `ctx` uninitialized.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_offline_pin API */
void sl_pin_deinit(sl_pin_ctx_t *ctx)
{
    if (ctx != NULL)
    {
        mbedtls_platform_zeroize(ctx, sizeof(*ctx));
    }
}
