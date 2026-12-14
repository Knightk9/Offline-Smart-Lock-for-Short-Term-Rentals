/**
 * @file test_sl_storage_mock.c
 * @brief Host unit test suite for `sl_storage_if_t` backed by `sl_storage_mock.c`.
 *
 * @note Validates secret storage, RTC watermark/trust persistence, anchor hash continuity,
 *       Active Whitelist W capacity (199 entries + overflow), Used OTP Set U (32 entries),
 *       Blacklist B (32 entries), 200-entry Audit Log ring-buffer wrap-around, pagination,
 *       wipe/reset semantics, NULL argument guards, and simulated I/O error propagation.
 */

#include "unity.h"
#include "sl_storage_mock.h"
#include <string.h>

/** @brief Active storage vtable under test. */
static const sl_storage_if_t *s_store = NULL;

/**
 * @brief Unity per-test setup hook: resets mock RAM and initializes storage.
 */
void setUp(void)
{
    sl_storage_mock_reset();
    s_store = sl_storage_mock_get();
    TEST_ASSERT_NOT_NULL(s_store);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->init());
}

/**
 * @brief Unity per-test teardown hook: clears any injected I/O error flags.
 */
void tearDown(void)
{
    sl_storage_mock_set_io_error(false);
}

/**
 * @brief Construct a deterministic 8-byte PIN hash from a 16-bit test identifier.
 *
 * @param[in]  id        Unique numeric tag for test fixtures.
 * @param[out] out_hash  8-byte destination buffer.
 */
static void make_pin_hash(uint16_t id, uint8_t out_hash[SL_PIN_HASH_SIZE])
{
    for (size_t i = 0U; i < SL_PIN_HASH_SIZE; ++i)
    {
        out_hash[i] = (uint8_t)(((uint32_t)id + (uint32_t)(i * 17U)) & 0xFFU);
    }
    out_hash[0] = (uint8_t)((id >> 8U) & 0xFFU);
    out_hash[1] = (uint8_t)(id & 0xFFU);
}

/**
 * @brief Construct a deterministic 20-byte Audit Log record fixture for ring-buffer tests.
 *
 * @param[in]  seq         Monotonic log sequence number (`log_id`).
 * @param[out] out_record  20-byte serialized record output.
 */
static void make_log_record(uint16_t seq, uint8_t out_record[SL_LOG_RECORD_SIZE])
{
    (void)memset(out_record, 0, SL_LOG_RECORD_SIZE);
    out_record[0] = (uint8_t)(seq & 0xFFU);
    out_record[1] = (uint8_t)((seq >> 8U) & 0xFFU);
    out_record[6] = (uint8_t)SL_LOG_EVT_PIN_UNLOCK;
    for (size_t i = 0U; i < SL_CHAIN_HASH_SIZE; ++i)
    {
        out_record[12U + i] = (uint8_t)(((uint32_t)seq * 7U + (uint32_t)i) & 0xFFU);
    }
}

/**
 * @brief Test saving, loading, and wiping `Master_Seed`, Master PIN hash, RTC state, and anchor.
 */
static void test_secrets_rtc_anchor_and_wipe(void)
{
    uint8_t seed_in[SL_KEY_SIZE_32B];
    uint8_t seed_out[SL_KEY_SIZE_32B];
    uint32_t dev_id_out = 0U;
    uint8_t salt_in[SL_PBKDF2_SALT_SIZE];
    uint8_t hash_in[SL_PBKDF2_HASH_SIZE];
    uint8_t salt_out[SL_PBKDF2_SALT_SIZE];
    uint8_t hash_out[SL_PBKDF2_HASH_SIZE];
    uint32_t rtc_utc = 0U;
    bool rtc_trusted = false;
    uint8_t anchor_in[SL_CHAIN_HASH_SIZE];
    uint8_t anchor_out[SL_CHAIN_HASH_SIZE];

    /* Unprovisioned loads must report storage error; genesis anchor must be zeros */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->load_master_seed(seed_out, &dev_id_out));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->load_master_pin_hash(salt_out, hash_out));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->load_rtc_state(&rtc_utc, &rtc_trusted));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->load_anchor_chain_hash(anchor_out));
    TEST_ASSERT_EACH_EQUAL_UINT8(0x00U, anchor_out, SL_CHAIN_HASH_SIZE);

    for (size_t i = 0U; i < sizeof(seed_in); ++i)
    {
        seed_in[i] = (uint8_t)(i + 1U);
    }
    for (size_t i = 0U; i < sizeof(salt_in); ++i)
    {
        salt_in[i] = (uint8_t)(0xA0U + i);
    }
    for (size_t i = 0U; i < sizeof(hash_in); ++i)
    {
        hash_in[i] = (uint8_t)(0xF0U - i);
    }
    for (size_t i = 0U; i < sizeof(anchor_in); ++i)
    {
        anchor_in[i] = (uint8_t)(0x50U + i);
    }

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->save_master_seed(seed_in, 0xA1B2C3D4U));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->load_master_seed(seed_out, &dev_id_out));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(seed_in, seed_out, SL_KEY_SIZE_32B);
    TEST_ASSERT_EQUAL_HEX32(0xA1B2C3D4U, dev_id_out);

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->save_master_pin_hash(salt_in, hash_in));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->load_master_pin_hash(salt_out, hash_out));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(salt_in, salt_out, SL_PBKDF2_SALT_SIZE);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(hash_in, hash_out, SL_PBKDF2_HASH_SIZE);

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->save_rtc_state(1796803200U, false));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->load_rtc_state(&rtc_utc, &rtc_trusted));
    TEST_ASSERT_EQUAL_UINT32(1796803200U, rtc_utc);
    TEST_ASSERT_FALSE(rtc_trusted);

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->save_anchor_chain_hash(anchor_in));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->load_anchor_chain_hash(anchor_out));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(anchor_in, anchor_out, SL_CHAIN_HASH_SIZE);

    /* Factory wipe must clear all saved state */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wipe_all_credentials());
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->load_master_seed(seed_out, &dev_id_out));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->load_master_pin_hash(salt_out, hash_out));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->load_anchor_chain_hash(anchor_out));
    TEST_ASSERT_EACH_EQUAL_UINT8(0x00U, anchor_out, SL_CHAIN_HASH_SIZE);
}

/**
 * @brief Test Active Whitelist W upsert, lookup, purge, Permanent preservation, and 199-slot cap.
 */
static void test_whitelist_capacity_update_and_purge(void)
{
    sl_whitelist_entry_t entry;
    sl_whitelist_entry_t found;

    for (uint16_t i = 0U; i < (uint16_t)SL_WHITELIST_MAX_ITEMS; ++i)
    {
        (void)memset(&entry, 0, sizeof(entry));
        make_pin_hash(i, entry.pin_hash);
        if (i == 0U)
        {
            entry.pin_type = (uint8_t)SL_PIN_TYPE_PERMANENT;
            entry.end_hour_utc = 0xFFFFFFFFU;
        }
        else
        {
            entry.pin_type = (uint8_t)SL_PIN_TYPE_DURATION;
            entry.end_hour_utc = 500000U + (uint32_t)i;
        }
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_upsert(&entry));
    }

    /* 200th distinct entry MUST fail with SL_ERR_STORAGE_FULL */
    (void)memset(&entry, 0, sizeof(entry));
    make_pin_hash(999U, entry.pin_hash);
    entry.pin_type = (uint8_t)SL_PIN_TYPE_DURATION;
    entry.end_hour_utc = 500999U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_FULL, (int32_t)s_store->wl_upsert(&entry));

    /* Updating an existing entry when full MUST still succeed */
    make_pin_hash(10U, entry.pin_hash);
    entry.pin_type = (uint8_t)SL_PIN_TYPE_DURATION;
    entry.end_hour_utc = 600010U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_upsert(&entry));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_find(entry.pin_hash, &found));
    TEST_ASSERT_EQUAL_UINT32(600010U, found.end_hour_utc);

    /* Purge entries with end_hour_utc <= 500050: indices 1..50 removed (except updated #10) */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_purge_expired(500050U));

    /* Entry #0 (Permanent) MUST survive */
    make_pin_hash(0U, entry.pin_hash);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_find(entry.pin_hash, &found));
    TEST_ASSERT_EQUAL_HEX32(0xFFFFFFFFU, found.end_hour_utc);

    /* Entry #50 (end_hour_utc == 500050) MUST be purged */
    make_pin_hash(50U, entry.pin_hash);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL, (int32_t)s_store->wl_find(entry.pin_hash, &found));

    /* Entry #51 (end_hour_utc == 500051 > 500050) MUST remain */
    make_pin_hash(51U, entry.pin_hash);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_find(entry.pin_hash, &found));

    /* Inserting new #999 now succeeds after freeing slots */
    make_pin_hash(999U, entry.pin_hash);
    entry.end_hour_utc = 500999U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->wl_upsert(&entry));
}

/**
 * @brief Test Used One-time Set U (32-entry cap, replay check, purge) and Blacklist B (32-entry cap).
 */
static void test_used_otp_and_blacklist_capacities(void)
{
    sl_used_otp_entry_t otp;
    uint8_t hash[SL_PIN_HASH_SIZE];

    /* Fill Used OTP U to 32 entries */
    for (uint16_t i = 0U; i < (uint16_t)SL_USED_OTP_MAX_ITEMS; ++i)
    {
        make_pin_hash((uint16_t)(1000U + i), otp.pin_hash);
        otp.expire_hour_utc = 499200U + (uint32_t)i;
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->otp_mark_used(&otp));
        TEST_ASSERT_TRUE(s_store->otp_is_used(otp.pin_hash));
    }

    make_pin_hash(1999U, otp.pin_hash);
    otp.expire_hour_utc = 499999U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_FULL, (int32_t)s_store->otp_mark_used(&otp));
    TEST_ASSERT_FALSE(s_store->otp_is_used(otp.pin_hash));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->otp_purge_expired(499209U));
    make_pin_hash(1009U, hash);
    TEST_ASSERT_FALSE(s_store->otp_is_used(hash));
    make_pin_hash(1010U, hash);
    TEST_ASSERT_TRUE(s_store->otp_is_used(hash));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->otp_mark_used(&otp));

    /* Fill Blacklist B to 32 entries */
    for (uint16_t i = 0U; i < (uint16_t)SL_BLACKLIST_MAX_ITEMS; ++i)
    {
        make_pin_hash((uint16_t)(2000U + i), hash);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->bl_add(hash, 510000U + i));
        TEST_ASSERT_TRUE(s_store->bl_is_revoked(hash));
    }

    /* Existing hash update in full Blacklist succeeds; 33rd distinct fails */
    make_pin_hash(2000U, hash);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->bl_add(hash, 520000U));

    make_pin_hash(2999U, hash);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_FULL, (int32_t)s_store->bl_add(hash, 520000U));
    TEST_ASSERT_FALSE(s_store->bl_is_revoked(hash));
}

/**
 * @brief Test 200-entry Audit Log ring buffer pagination, wrap-around, and `anchor_chain_hash`.
 */
static void test_audit_log_ring_buffer_wraparound_and_pagination(void)
{
    uint8_t rec[SL_LOG_RECORD_SIZE];
    uint8_t page[SL_LOGS_PER_PAGE * SL_LOG_RECORD_SIZE];
    uint8_t anchor[SL_CHAIN_HASH_SIZE];
    uint8_t last_hash[SL_CHAIN_HASH_SIZE];
    uint8_t expected_rec1[SL_LOG_RECORD_SIZE];
    uint8_t expected_rec205[SL_LOG_RECORD_SIZE];
    uint8_t count = 0U;
    bool has_more = true;

    TEST_ASSERT_EQUAL_UINT16(0U, s_store->log_get_total_count());
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->log_get_last_chain_hash(last_hash));
    TEST_ASSERT_EACH_EQUAL_UINT8(0x00U, last_hash, SL_CHAIN_HASH_SIZE);

    /* Append 200 entries: anchor MUST still be all zeros */
    for (uint16_t seq = 1U; seq <= (uint16_t)SL_AUDIT_LOG_MAX_ITEMS; ++seq)
    {
        make_log_record(seq, rec);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->log_append(rec));
    }
    TEST_ASSERT_EQUAL_UINT16(200U, s_store->log_get_total_count());
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->load_anchor_chain_hash(anchor));
    TEST_ASSERT_EACH_EQUAL_UINT8(0x00U, anchor, SL_CHAIN_HASH_SIZE);

    /* Append 5 more (seq 201..205): record #5's chain_hash becomes anchor, oldest is #6 */
    for (uint16_t seq = 201U; seq <= 205U; ++seq)
    {
        make_log_record(seq, rec);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->log_append(rec));
    }
    TEST_ASSERT_EQUAL_UINT16(200U, s_store->log_get_total_count());

    make_log_record(5U, expected_rec1);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->load_anchor_chain_hash(anchor));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(&expected_rec1[12], anchor, SL_CHAIN_HASH_SIZE);

    make_log_record(205U, expected_rec205);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->log_get_last_chain_hash(last_hash));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(&expected_rec205[12], last_hash, SL_CHAIN_HASH_SIZE);

    /* Page 0 (max_count = 8 capped to 6): returns records seq 6..11 with has_more == true */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->log_get_page(0U, 8U, page, &count, &has_more));
    TEST_ASSERT_EQUAL_UINT8(6U, count);
    TEST_ASSERT_TRUE(has_more);
    for (uint8_t i = 0U; i < 6U; ++i)
    {
        make_log_record((uint16_t)(6U + i), rec);
        TEST_ASSERT_EQUAL_UINT8_ARRAY(rec, &page[(size_t)i * SL_LOG_RECORD_SIZE],
                                      SL_LOG_RECORD_SIZE);
    }

    /* Tail page start_idx = 198: returns seq 204..205 with has_more == false */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->log_get_page(198U, 6U, page, &count, &has_more));
    TEST_ASSERT_EQUAL_UINT8(2U, count);
    TEST_ASSERT_FALSE(has_more);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expected_rec205, &page[SL_LOG_RECORD_SIZE], SL_LOG_RECORD_SIZE);

    /* Out-of-range start_idx returns count = 0 */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->log_get_page(200U, 6U, page, &count, &has_more));
    TEST_ASSERT_EQUAL_UINT8(0U, count);
    TEST_ASSERT_FALSE(has_more);
}

/**
 * @brief Test NULL parameter guards and simulated `SL_ERR_STORAGE_IO` error paths.
 */
static void test_invalid_args_and_io_errors(void)
{
    uint8_t buf[32];
    uint32_t u32_val = 0U;
    bool b_val = false;
    uint8_t cnt = 0U;
    sl_whitelist_entry_t wl;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->save_master_seed(NULL, 1U));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->load_master_seed(NULL, &u32_val));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->save_master_pin_hash(NULL, buf));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->load_master_pin_hash(buf, NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->load_rtc_state(NULL, &b_val));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->save_anchor_chain_hash(NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->load_anchor_chain_hash(NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG, (int32_t)s_store->log_append(NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->log_get_page(0U, 0U, buf, &cnt, &b_val));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->log_get_last_chain_hash(NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->wl_find(NULL, &wl));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG, (int32_t)s_store->wl_upsert(NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)s_store->otp_mark_used(NULL));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG, (int32_t)s_store->bl_add(NULL, 1U));
    TEST_ASSERT_FALSE(s_store->otp_is_used(NULL));
    TEST_ASSERT_FALSE(s_store->bl_is_revoked(NULL));

    /* Simulated I/O failure propagation */
    sl_storage_mock_set_io_error(true);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO, (int32_t)s_store->init());
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->save_master_seed(buf, 1U));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->save_rtc_state(100U, true));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO, (int32_t)s_store->log_append(buf));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->wipe_all_credentials());
}

/**
 * @brief Host unit test runner entry point for `test_sl_storage_mock`.
 *
 * @return Zero if all Unity tests pass, non-zero otherwise.
 */
int main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_secrets_rtc_anchor_and_wipe);
    RUN_TEST(test_whitelist_capacity_update_and_purge);
    RUN_TEST(test_used_otp_and_blacklist_capacities);
    RUN_TEST(test_audit_log_ring_buffer_wraparound_and_pagination);
    RUN_TEST(test_invalid_args_and_io_errors);
    return UNITY_END();
}
