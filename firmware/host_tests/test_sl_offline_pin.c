/**
 * @file test_sl_offline_pin.c
 * @brief Host unit test suite for `sl_offline_pin` (Vectors 7-11 and 12+ policy/edge scenarios).
 *
 * @note Verifies Tweak-StartHour 30-bit Feistel Cycle-Walking (V=1, 17-bit AuthTag), Phase 1
 *       B -> U -> W lookups, Phase 2 24h trial decryption + minute >= 58 clock-skew handling,
 *       Duration/One-time/Permanent lifecycles, Blacklist revocation, DS3231 RTC tamper detection
 *       (rollback / 365-day jump / OSF), progressive 60s -> 300s lockout, and Master PIN PBKDF2.
 */

#include "unity.h"
#include "sl_crypto.h"
#include "sl_offline_pin.h"
#include "sl_storage_mock.h"
#include <string.h>

/** @brief Frozen Vector 1 device ID (`0xA1B2C3D4`). */
#define TEST_DEVICE_ID (2712847316U)

/** @brief Default progressive lockout parameters matching SPEC v1.0. */
#define TEST_MAX_FAILED_TRIES  (5U)
#define TEST_LOCKOUT_FIRST_S   (60U)
#define TEST_LOCKOUT_REPEAT_S  (300U)

static const sl_storage_if_t *s_store = NULL;
static sl_keyset_t s_keys;
static sl_pin_ctx_t s_ctx;

/**
 * @brief Decode a single ASCII hexadecimal nibble.
 */
static uint8_t hex_nibble(char ch)
{
    uint8_t val = 0xFFU;

    if ((ch >= '0') && (ch <= '9'))
    {
        val = (uint8_t)(ch - '0');
    }
    else if ((ch >= 'a') && (ch <= 'f'))
    {
        val = (uint8_t)((ch - 'a') + 10);
    }
    else if ((ch >= 'A') && (ch <= 'F'))
    {
        val = (uint8_t)((ch - 'A') + 10);
    }
    else
    {
        val = 0xFFU;
    }

    return val;
}

/**
 * @brief Decode a hexadecimal string into raw bytes.
 */
static void hex_to_bytes(const char *hex_str, uint8_t *out_buf, size_t expected_len)
{
    TEST_ASSERT_NOT_NULL(hex_str);
    TEST_ASSERT_NOT_NULL(out_buf);
    TEST_ASSERT_EQUAL_UINT32((uint32_t)(expected_len * 2U), (uint32_t)strlen(hex_str));

    for (size_t i = 0U; i < expected_len; ++i)
    {
        const uint8_t hi = hex_nibble(hex_str[2U * i]);
        const uint8_t lo = hex_nibble(hex_str[(2U * i) + 1U]);
        TEST_ASSERT_TRUE(hi <= 0x0FU);
        TEST_ASSERT_TRUE(lo <= 0x0FU);
        out_buf[i] = (uint8_t)(((uint32_t)hi << 4U) | (uint32_t)lo);
    }
}

/**
 * @brief Unity per-test setup: resets RAM mock, derives Vector 1 keys, initializes `sl_pin_ctx_t`.
 */
void setUp(void)
{
    uint8_t seed[SL_KEY_SIZE_32B];
    uint8_t mpin_salt[SL_PBKDF2_SALT_SIZE];
    uint8_t mpin_hash[SL_PBKDF2_HASH_SIZE];
    sl_pin_config_t cfg;

    sl_storage_mock_reset();
    s_store = sl_storage_mock_get();
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->init());

    hex_to_bytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", seed,
                 sizeof(seed));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(seed, TEST_DEVICE_ID, &s_keys));

    /* Preload Vector 11 Master PIN PBKDF2 hash ("123456") */
    hex_to_bytes("9f8e7d6c5b4a39281706f5e4d3c2b1a0", mpin_salt, sizeof(mpin_salt));
    hex_to_bytes("7b6fda4de5dbbe43b9edf06e0ca7be5e3347bee0e232c16afce8f647f38efde1", mpin_hash,
                 sizeof(mpin_hash));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->save_master_pin_hash(mpin_salt, mpin_hash));

    cfg.device_id = TEST_DEVICE_ID;
    cfg.max_failed_tries = TEST_MAX_FAILED_TRIES;
    cfg.lockout_first_sec = TEST_LOCKOUT_FIRST_S;
    cfg.lockout_repeat_sec = TEST_LOCKOUT_REPEAT_S;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_pin_init(&s_ctx, &cfg, &s_keys, s_store));
}

/**
 * @brief Unity per-test teardown: deinitializes PIN context and clears error injection.
 */
void tearDown(void)
{
    sl_storage_mock_set_io_error(false);
    sl_pin_deinit(&s_ctx);
}

/**
 * @brief Vector 7: Duration 45h PIN with >= 2 Cycle-Walking steps lifecycle (Phase 2 -> Phase 1 -> expired).
 */
static void test_vector_07_duration_45h_cycle_walk_lifecycle(void)
{
    static const char pin_v7[9] = {'2', '7', '1', '0', '1', '8', '8', '8', '3'};
    sl_pin_verify_result_t res;
    uint8_t hash_v7[SL_PIN_HASH_SIZE];
    sl_whitelist_entry_t wl_entry;

    /* 1. Activation at +2h inside 24h window -> Phase 2 decrypt + write Whitelist W */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850120U, true, &res));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_PIN_TYPE_DURATION, (int32_t)res.pin_type);
    TEST_ASSERT_EQUAL_UINT32(499123U, res.start_hour_utc);
    TEST_ASSERT_EQUAL_UINT32(499168U, res.end_hour_utc);
    TEST_ASSERT_TRUE(res.newly_activated);

    /* Confirm exact frozen PinHash_8B stored in Whitelist W */
    hex_to_bytes("1706056097dcf8be", hash_v7, sizeof(hash_v7));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_find(hash_v7, &wl_entry));
    TEST_ASSERT_EQUAL_UINT32(499168U, wl_entry.end_hour_utc);

    /* Same-second timestamp on activated Vector 7 exercises saved_utc == now_utc_sec branch */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850120U, true, &res));
    TEST_ASSERT_FALSE(res.newly_activated);

    /* Explicit caller_rtc_trusted == false rejects activated Duration PIN in W */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_RTC_TAMPER,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850150U, false, &res));

    /* Reset RTC state and test normal Phase 1 reuse at +30h (beyond 24h window) */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->save_rtc_state(1796850120U, true));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796950800U, true, &res));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_PIN_TYPE_DURATION, (int32_t)res.pin_type);
    TEST_ASSERT_EQUAL_UINT32(499168U, res.end_hour_utc);
    TEST_ASSERT_FALSE(res.newly_activated);

    /* 3. Attempt after expiry (+46h, hour 499169 >= 499168) -> purged & rejected */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1797008400U, true, &res));
}

/**
 * @brief Vector 8: Short Duration 2h rejects late activation at delta = 5 (`SL_ERR_PIN_EXPIRED`).
 */
static void test_vector_08_duration_2h_late_activation_rejected(void)
{
    static const char pin_v8[9] = {'2', '5', '4', '5', '1', '1', '1', '9', '9'};
    sl_pin_verify_result_t res;

    /* Late entry at delta = 5 >= d = 2 (no prior activation in W) -> SL_ERR_PIN_EXPIRED */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_PIN_EXPIRED,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1796817600U, true, &res));

    /* Reset RTC watermark and verify valid activation at delta = 1 */
    setUp();
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1796803200U, true, &res));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_PIN_TYPE_DURATION, (int32_t)res.pin_type);
    TEST_ASSERT_EQUAL_UINT32(499111U, res.start_hour_utc);
    TEST_ASSERT_EQUAL_UINT32(499113U, res.end_hour_utc);
    TEST_ASSERT_TRUE(res.newly_activated);
}

/**
 * @brief Vector 9: One-time PIN unlocks once and rejects second use with `SL_ERR_REPLAY_DETECTED`.
 */
static void test_vector_09_onetime_pin_single_use_and_replay_reject(void)
{
    static const char pin_v9[9] = {'6', '4', '0', '0', '4', '2', '5', '4', '6'};
    sl_pin_verify_result_t res;

    /* First use within 24h window -> SL_OK and recorded in Used Set U */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v9, 1796814000U, true, &res));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_PIN_TYPE_ONETIME, (int32_t)res.pin_type);
    TEST_ASSERT_EQUAL_UINT32(499136U, res.end_hour_utc);
    TEST_ASSERT_TRUE(res.newly_activated);

    /* Replay attempt inside same 24h window -> SL_ERR_REPLAY_DETECTED */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_REPLAY_DETECTED,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v9, 1796814060U, true, &res));
}

/**
 * @brief Vector 10: Permanent PIN activates into W and survives `rtc_trusted == false` and >365d jump.
 */
static void test_vector_10_permanent_pin_survives_rtc_tamper(void)
{
    static const char pin_v10[9] = {'1', '4', '8', '7', '5', '8', '6', '3', '3'};
    sl_pin_verify_result_t res;

    /* Activate Permanent PIN cleanly */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v10, 1796821200U, true, &res));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_PIN_TYPE_PERMANENT, (int32_t)res.pin_type);
    TEST_ASSERT_EQUAL_HEX32(0xFFFFFFFFU, res.end_hour_utc);
    TEST_ASSERT_TRUE(res.newly_activated);

    /* With rtc_trusted == false, activated Permanent PIN MUST still unlock */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v10, 1796825000U, false, &res));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_PIN_TYPE_PERMANENT, (int32_t)res.pin_type);
    TEST_ASSERT_FALSE(res.newly_activated);
}

/**
 * @brief Verify Blacklist B takes priority over Whitelist W and Used OTP U (`B -> U -> W`).
 */
static void test_pin_revoke_blacklist_priority(void)
{
    static const char pin_v7[9] = {'2', '7', '1', '0', '1', '8', '8', '8', '3'};
    uint8_t hash_v7[SL_PIN_HASH_SIZE];

    /* Activate Vector 7 into Whitelist W first */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850120U, true, NULL));

    /* Revoke via Blacklist B */
    hex_to_bytes("1706056097dcf8be", hash_v7, sizeof(hash_v7));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_pin_revoke(&s_ctx, hash_v7, 499168U));

    /* Subsequent verification MUST hit B before W and return SL_ERR_PIN_BLACKLISTED */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_PIN_BLACKLISTED,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796853600U, true, NULL));
}

/**
 * @brief Verify DS3231 RTC tamper enforcement (OSF, rollback, >365d jump) & 364d boundary pass.
 */
static void test_rtc_tamper_blocking_and_365_day_threshold(void)
{
    static const char pin_v7[9] = {'2', '7', '1', '0', '1', '8', '8', '8', '3'};
    static const char pin_v8[9] = {'2', '5', '4', '5', '1', '1', '1', '9', '9'};
    static const char pin_v10[9] = {'1', '4', '8', '7', '5', '8', '6', '3', '3'};
    static const char master_pin[6] = {'1', '2', '3', '4', '5', '6'};

    /* Activate Vector 7 (Duration) and Vector 10 (Permanent) while RTC is trusted */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850120U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v10, 1796850120U, true, NULL));

    /* 1. 364-day jump forward (<= 365 days) must NOT trigger RTC tamper */
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_pin_verify(&s_ctx, pin_v10, 1796850120U + (364U * 86400U), true, NULL));

    /* 2. Reset baseline & test > 365-day jump forward -> triggers tamper & persists false */
    setUp();
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850120U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v10, 1796850120U, true, NULL));

    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_RTC_TAMPER,
        (int32_t)sl_pin_verify(&s_ctx, pin_v7, 1796850120U + (366U * 86400U), true, NULL));

    /* Once latched false in storage, unactivated PIN & Duration PIN stay blocked even if caller passes true */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_RTC_TAMPER,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1796850200U, true, NULL));

    /* Permanent PIN and 6-digit Master PIN MUST continue working during RTC_TAMPER */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v10, 1796850200U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_master_pin_verify(&s_ctx, master_pin, 1796850200U, NULL));

    /* 3. Rollback attack (now_utc_sec < saved last_valid_utc) -> SL_ERR_RTC_TAMPER */
    setUp();
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->save_rtc_state(1800000000U, true));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_RTC_TAMPER,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1799999900U, true, NULL));

    /* 4. Pre-2026 epoch timestamp -> SL_ERR_RTC_TAMPER */
    setUp();
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_RTC_TAMPER,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1700000000U, false, NULL));
}

/**
 * @brief Verify minute >= 58 forward clock-skew tolerance (`delta = -1`) vs minute 57 rejection.
 */
static void test_clock_skew_minute_58_59_boundary(void)
{
    static const char pin_v8[9] = {'2', '5', '4', '5', '1', '1', '1', '9', '9'};
    sl_pin_verify_result_t res;

    /* Vector 8 StartHour is 499111 (499110 ends at 1796799600).
     * At 499110h + 57m59s (1796799479), delta = -1 MUST NOT match. */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1796799479U, true, &res));

    /* At 499110h + 58m00s (1796799480), delta = -1 MUST match T = 499111 */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, pin_v8, 1796799480U, true, &res));
    TEST_ASSERT_EQUAL_UINT32(499111U, res.start_hour_utc);
    TEST_ASSERT_EQUAL_UINT32(499113U, res.end_hour_utc);
    TEST_ASSERT_TRUE(res.newly_activated);
}

/**
 * @brief Verify progressive keypad lockout (5 fails -> 60s, next 5 fails -> 300s) and counter reset.
 */
static void test_progressive_lockout_60s_to_300s_and_reset(void)
{
    static const char wrong_pin[9] = {'0', '0', '0', '0', '0', '0', '0', '0', '0'};
    static const char valid_v8[9] = {'2', '5', '4', '5', '1', '1', '1', '9', '9'};
    sl_pin_verify_result_t res;
    uint32_t t = 1796800000U;

    /* Ensure wrong_pin is strictly invalid (4 tries -> SL_ERR_AUTH_FAIL) */
    for (uint32_t i = 0U; i < 4U; ++i)
    {
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                (int32_t)sl_pin_verify(&s_ctx, wrong_pin, t + i, true, &res));
        TEST_ASSERT_EQUAL_UINT32(0U, res.lockout_remaining_sec);
    }

    /* 5th failure triggers 60-second lockout */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                            (int32_t)sl_pin_verify(&s_ctx, wrong_pin, t + 10U, true, &res));
    TEST_ASSERT_EQUAL_UINT32(60U, res.lockout_remaining_sec);

    /* Even a valid PIN at t + 40s (30s left) MUST be rejected with SL_ERR_LOCKED_OUT */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, t + 40U, true, &res));
    TEST_ASSERT_EQUAL_UINT32(30U, res.lockout_remaining_sec);

    /* After 60s cooldown expires (t + 70s), next 5 wrong attempts escalate to 300s lockout */
    t = t + 70U;
    for (uint32_t i = 0U; i < 4U; ++i)
    {
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                (int32_t)sl_pin_verify(&s_ctx, wrong_pin, t + i, true, &res));
    }
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                            (int32_t)sl_pin_verify(&s_ctx, wrong_pin, t + 10U, true, &res));
    TEST_ASSERT_EQUAL_UINT32(300U, res.lockout_remaining_sec);

    /* After 300s cooldown, valid PIN unlocks and resets lockout stage back to 0 (60s again) */
    t = t + 310U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, t, true, &res));

    for (uint32_t i = 0U; i < 4U; ++i)
    {
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                (int32_t)sl_pin_verify(&s_ctx, wrong_pin, t + 1U + i, true, &res));
    }
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                            (int32_t)sl_pin_verify(&s_ctx, wrong_pin, t + 5U, true, &res));
    TEST_ASSERT_EQUAL_UINT32(60U, res.lockout_remaining_sec);

    sl_pin_reset_lockout(&s_ctx);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, t + 6U, true, &res));
}

/**
 * @brief Vector 11: Master PIN 6-digit PBKDF2 verification and shared lockout behavior.
 */
static void test_vector_11_master_pin_verify_and_lockout(void)
{
    static const char mpin_ok[6] = {'1', '2', '3', '4', '5', '6'};
    static const char mpin_bad[6] = {'9', '9', '9', '9', '9', '9'};
    sl_pin_verify_result_t res;
    uint32_t t = 1796800000U;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_ok, t, &res));

    for (uint32_t i = 0U; i < 4U; ++i)
    {
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                (int32_t)sl_master_pin_verify(&s_ctx, mpin_bad, t + i, &res));
    }
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_bad, t + 5U, &res));
    TEST_ASSERT_EQUAL_UINT32(60U, res.lockout_remaining_sec);

    /* Still locked out 10s later even with correct Master PIN */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_ok, t + 15U, &res));

    /* Unlocked after 60s */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_ok, t + 65U, &res));
}

/**
 * @brief Test invalid arguments, non-digit inputs, deinit, and storage failure propagation.
 */
static void test_invalid_inputs_deinit_and_storage_errors(void)
{
    static const char bad_digits[9] = {'1', '2', '3', 'A', '5', '6', '7', '8', '9'};
    static const char valid_v8[9] = {'2', '5', '4', '5', '1', '1', '1', '9', '9'};
    static const char mpin_bad_char[6] = {'1', '2', '3', '4', '5', 'x'};
    static const char mpin_ok[6] = {'1', '2', '3', '4', '5', '6'};
    uint8_t dummy_hash[SL_PIN_HASH_SIZE] = {0};
    sl_pin_config_t bad_cfg = {TEST_DEVICE_ID, 0U, 60U, 300U};
    sl_pin_config_t good_cfg = {TEST_DEVICE_ID, 5U, 60U, 300U};
    sl_pin_ctx_t local_ctx;
    sl_whitelist_entry_t dummy_wl;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_init(NULL, &bad_cfg, &s_keys, s_store));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_init(&local_ctx, &bad_cfg, &s_keys, s_store));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_init(&local_ctx, NULL, &s_keys, s_store));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_init(&local_ctx, &good_cfg, NULL, s_store));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_init(&local_ctx, &good_cfg, &s_keys, NULL));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_verify(NULL, valid_v8, 1796803200U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_verify(&s_ctx, NULL, 1796803200U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_verify(&s_ctx, bad_digits, 1796803200U, true, NULL));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_bad_char, 1796803200U, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_master_pin_verify(NULL, mpin_ok, 1796803200U, NULL));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_revoke(&s_ctx, NULL, 500000U));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_revoke(NULL, dummy_hash, 500000U));

    /* Fill Whitelist W to 199 entries -> Phase 2 activation must propagate SL_ERR_STORAGE_FULL */
    (void)memset(&dummy_wl, 0, sizeof(dummy_wl));
    dummy_wl.pin_type = (uint8_t)SL_PIN_TYPE_PERMANENT;
    dummy_wl.end_hour_utc = 0xFFFFFFFFU;
    for (uint16_t i = 0U; i < (uint16_t)SL_WHITELIST_MAX_ITEMS; ++i)
    {
        dummy_wl.pin_hash[0] = (uint8_t)((i >> 8U) & 0xFFU);
        dummy_wl.pin_hash[1] = (uint8_t)(i & 0xFFU);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_upsert(&dummy_wl));
    }
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_FULL,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, 1796803200U, true, NULL));

    /* Trigger lockout cleanly with out_result == NULL on 5th fail and locked calls */
    setUp();
    {
        static const char wrong_pin[9] = {'0', '0', '0', '0', '0', '0', '0', '0', '0'};
        for (uint32_t i = 0U; i < 4U; ++i)
        {
            TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                    (int32_t)sl_pin_verify(&s_ctx, wrong_pin, 1796800000U, true,
                                                           NULL));
        }
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                                (int32_t)sl_pin_verify(&s_ctx, wrong_pin, 1796800000U, true,
                                                       NULL));
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                                (int32_t)sl_pin_verify(&s_ctx, valid_v8, 1796800010U, true,
                                                       NULL));
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_LOCKED_OUT,
                                (int32_t)sl_master_pin_verify(&s_ctx, mpin_ok, 1796800010U, NULL));
    }

    /* Reset lockout and test storage I/O error propagation (purge path and wl_find path) */
    setUp();
    sl_storage_mock_set_io_error(true);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, 1796803200U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, 1796803200U, false, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_ok, 1796803200U, NULL));
    sl_storage_mock_set_io_error(false);

    /* Deinit clears context and rejects future calls safely */
    sl_pin_deinit(&s_ctx);
    sl_pin_deinit(NULL);
    sl_pin_reset_lockout(NULL);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_verify(&s_ctx, valid_v8, 1796803200U, true, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_master_pin_verify(&s_ctx, mpin_ok, 1796803200U, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_pin_revoke(&s_ctx, dummy_hash, 500000U));
}

/**
 * @brief Host unit test runner entry point for `test_sl_offline_pin`.
 *
 * @return Zero if all Unity tests pass, non-zero otherwise.
 */
int main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_vector_07_duration_45h_cycle_walk_lifecycle);
    RUN_TEST(test_vector_08_duration_2h_late_activation_rejected);
    RUN_TEST(test_vector_09_onetime_pin_single_use_and_replay_reject);
    RUN_TEST(test_vector_10_permanent_pin_survives_rtc_tamper);
    RUN_TEST(test_pin_revoke_blacklist_priority);
    RUN_TEST(test_rtc_tamper_blocking_and_365_day_threshold);
    RUN_TEST(test_clock_skew_minute_58_59_boundary);
    RUN_TEST(test_progressive_lockout_60s_to_300s_and_reset);
    RUN_TEST(test_vector_11_master_pin_verify_and_lockout);
    RUN_TEST(test_invalid_inputs_deinit_and_storage_errors);
    return UNITY_END();
}
