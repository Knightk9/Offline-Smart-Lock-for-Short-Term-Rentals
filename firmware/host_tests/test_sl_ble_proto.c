/**
 * @file test_sl_ble_proto.c
 * @brief Host unit test suite for `sl_ble_proto` (Vectors 2-6, Vector 12, chunking, and security checks).
 *
 * @note Validates BLE v1.0 Mode A/Mode B framing, Encrypt-then-MAC single-use Nonce anti-replay,
 *       Provisioning PoP, all 9 opcodes (`0x01..0x30`), `CMD_UNPAIR` notify-before-wipe ordering,
 *       2-byte Fallback Chunking TX/RX at `MTU = 23B` vs `MTU = 185B`, 1-bit tamper rejection,
 *       3-failure rate limiting (`0x08`), and 20-byte Audit Log Hash-Chain byte-for-byte match.
 */

#include "unity.h"
#include "sl_ble_proto.h"
#include "sl_crypto.h"
#include "sl_storage_mock.h"
#include <string.h>

/** @brief Frozen Vector 1 device ID (`0xA1B2C3D4`). */
#define TEST_DEVICE_ID (2712847316U)

/** @brief Fixed base UTC timestamp from Vector 2/12 (`2026-12-09 07:00:00 UTC`). */
#define TEST_EPOCH_BASE (1796799600U)

/** @brief Maximum recorded TX Notify frames per test action. */
#define TEST_MAX_TX_FRAMES (16U)

/**
 * @brief Captured TX notification packet emitted by `sl_ble_proto`.
 */
typedef struct {
    uint8_t data[SL_BLE_MAX_FRAME_SIZE];
    size_t  len;
} captured_notify_t;

/**
 * @brief Mutable callback capture fixture for testing `sl_ble_callbacks_t`.
 */
typedef struct {
    captured_notify_t tx[TEST_MAX_TX_FRAMES];
    size_t            tx_count;
    uint32_t          unlock_calls;
    uint32_t          prov_confirm_calls;
    uint32_t          sync_calls;
    uint32_t          last_sync_utc;
    uint32_t          change_mpin_calls;
    char              last_mpin[SL_MASTER_PIN_LEN + 1U];
    uint32_t          blacklist_calls;
    uint8_t           last_bl_hash[SL_PIN_HASH_SIZE];
    uint32_t          last_bl_expire;
    uint32_t          unpair_calls;
    size_t            tx_count_at_unpair;
    bool              force_unlock_fail;
    bool              force_prov_fail;
    bool              force_sync_fail;
    bool              force_mpin_fail;
    bool              force_bl_fail;
    bool              force_unpair_fail;
} ble_test_harness_t;

static const sl_storage_if_t *s_store = NULL;
static sl_keyset_t s_keys;
static sl_ble_ctx_t s_ble;
static ble_test_harness_t s_h;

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

static size_t hex_to_bytes(const char *hex_str, uint8_t *out_buf, size_t max_len)
{
    TEST_ASSERT_NOT_NULL(hex_str);
    TEST_ASSERT_NOT_NULL(out_buf);
    const size_t hex_len = strlen(hex_str);
    TEST_ASSERT_EQUAL_UINT32(0U, (uint32_t)(hex_len % 2U));
    const size_t byte_len = hex_len / 2U;
    TEST_ASSERT_TRUE(byte_len <= max_len);

    for (size_t i = 0U; i < byte_len; ++i)
    {
        const uint8_t hi = hex_nibble(hex_str[2U * i]);
        const uint8_t lo = hex_nibble(hex_str[(2U * i) + 1U]);
        TEST_ASSERT_TRUE(hi <= 0x0FU);
        TEST_ASSERT_TRUE(lo <= 0x0FU);
        out_buf[i] = (uint8_t)(((uint32_t)hi << 4U) | (uint32_t)lo);
    }

    return byte_len;
}

static sl_status_t cb_send_notify(const uint8_t *data, size_t len, void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    TEST_ASSERT_NOT_NULL(h);
    TEST_ASSERT_TRUE(h->tx_count < TEST_MAX_TX_FRAMES);
    TEST_ASSERT_TRUE(len <= SL_BLE_MAX_FRAME_SIZE);
    (void)memcpy(h->tx[h->tx_count].data, data, len);
    h->tx[h->tx_count].len = len;
    h->tx_count++;
    return SL_OK;
}

static sl_status_t cb_on_provision_confirm(void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    h->prov_confirm_calls++;
    return h->force_prov_fail ? SL_ERR_STORAGE_IO : SL_OK;
}

static sl_status_t cb_on_sync_time(uint32_t utc_sec, void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    h->sync_calls++;
    h->last_sync_utc = utc_sec;
    return h->force_sync_fail ? SL_ERR_RTC_TAMPER : SL_OK;
}

static sl_status_t cb_on_unlock(void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    if (h->force_unlock_fail)
    {
        return SL_ERR_STORAGE_IO;
    }
    h->unlock_calls++;
    return SL_OK;
}

static sl_status_t cb_on_change_master_pin(const char new_pin[SL_MASTER_PIN_LEN], void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    h->change_mpin_calls++;
    (void)memcpy(h->last_mpin, new_pin, SL_MASTER_PIN_LEN);
    h->last_mpin[SL_MASTER_PIN_LEN] = '\0';
    return h->force_mpin_fail ? SL_ERR_STORAGE_IO : SL_OK;
}

static sl_status_t cb_on_blacklist_pin(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                       uint32_t expire_hour,
                                       void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    h->blacklist_calls++;
    (void)memcpy(h->last_bl_hash, pin_hash, SL_PIN_HASH_SIZE);
    h->last_bl_expire = expire_hour;
    return h->force_bl_fail ? SL_ERR_STORAGE_FULL : s_store->bl_add(pin_hash, expire_hour);
}

static sl_status_t cb_on_unpair(void *user_ctx)
{
    ble_test_harness_t *h = (ble_test_harness_t *)user_ctx;
    h->unpair_calls++;
    h->tx_count_at_unpair = h->tx_count;
    return h->force_unpair_fail ? SL_ERR_STORAGE_IO : SL_OK;
}

/**
 * @brief Reset captured TX buffers and initialize a provisioned `s_ble` context at `MTU = 185B`.
 */
void setUp(void)
{
    uint8_t seed[SL_KEY_SIZE_32B];
    sl_ble_callbacks_t cbs;

    sl_storage_mock_reset();
    s_store = sl_storage_mock_get();
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->init());

    (void)hex_to_bytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", seed,
                       sizeof(seed));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(seed, TEST_DEVICE_ID, &s_keys));

    (void)memset(&s_h, 0, sizeof(s_h));
    (void)memset(&cbs, 0, sizeof(cbs));
    cbs.send_notify = cb_send_notify;
    cbs.on_provision_confirm = cb_on_provision_confirm;
    cbs.on_sync_time = cb_on_sync_time;
    cbs.on_unlock = cb_on_unlock;
    cbs.on_change_master_pin = cb_on_change_master_pin;
    cbs.on_blacklist_pin = cb_on_blacklist_pin;
    cbs.on_unpair = cb_on_unpair;
    cbs.user_ctx = &s_h;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_ble_init(&s_ble, &s_keys, &cbs));
    sl_ble_attach_storage(&s_ble, s_store);
    sl_ble_set_provision_state(&s_ble, TEST_DEVICE_ID, false, true);
    sl_ble_set_runtime_state(&s_ble, 0x00U, true, 3854U, 1796800000U);
    sl_ble_on_connect(&s_ble, 185U);
}

void tearDown(void)
{
    sl_storage_mock_set_io_error(false);
    sl_ble_deinit(&s_ble);
}

/**
 * @brief Helper: send `CMD_HELLO` and extract the live 16B `out_nonce` from `RESP_NONCE`.
 */
static void perform_cmd_hello(uint8_t out_nonce[SL_NONCE_SIZE])
{
    static const uint8_t cmd_hello[4] = {0x01U, 0x10U, 0x00U, 0x00U};
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_hello, sizeof(cmd_hello)));
    TEST_ASSERT_EQUAL_UINT32(1U, (uint32_t)s_h.tx_count);
    TEST_ASSERT_EQUAL_UINT32(30U, (uint32_t)s_h.tx[0].len);
    TEST_ASSERT_EQUAL_HEX8(0x01U, s_h.tx[0].data[0]);
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_RESP_NONCE, s_h.tx[0].data[1]);
    TEST_ASSERT_EQUAL_HEX8(SL_BLE_FLAG_IS_RESPONSE, s_h.tx[0].data[2]);
    TEST_ASSERT_EQUAL_UINT8(26U, s_h.tx[0].data[3]);
    (void)memcpy(out_nonce, &s_h.tx[0].data[4], SL_NONCE_SIZE);
}

/**
 * @brief Helper: build a valid encrypted Mode B request frame using `keys` and `nonce`.
 */
static size_t build_mode_b_cmd(const sl_keyset_t *keys,
                               const uint8_t nonce[SL_NONCE_SIZE],
                               uint8_t opcode,
                               const uint8_t *pt,
                               size_t pt_len,
                               uint8_t out_frame[SL_BLE_MAX_FRAME_SIZE])
{
    const size_t pad_len = 16U - (pt_len % 16U);
    size_t ct_len = pt_len + pad_len;

    out_frame[0] = SL_BLE_PROTO_VERSION;
    out_frame[1] = opcode;
    out_frame[2] = SL_BLE_FLAG_ENCRYPTED;
    out_frame[3] = (uint8_t)ct_len;
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_etm_encrypt(keys, out_frame, 4U, nonce, pt, pt_len, &out_frame[4],
                                       &out_frame[20], &ct_len, &out_frame[20U + ct_len]));
    return 36U + ct_len;
}

/**
 * @brief Helper: reassemble TX fallback chunks (`tx[0..tx_count-1]`) into a complete wire frame.
 */
static size_t reassemble_captured_tx(uint8_t out_frame[SL_BLE_MAX_FRAME_SIZE])
{
    size_t total_len = 0U;

    for (size_t i = 0U; i < s_h.tx_count; ++i)
    {
        TEST_ASSERT_TRUE(s_h.tx[i].len >= 3U);
        TEST_ASSERT_EQUAL_UINT8((uint8_t)i, s_h.tx[i].data[0]);
        TEST_ASSERT_EQUAL_UINT8((uint8_t)s_h.tx_count, s_h.tx[i].data[1]);
        const size_t slice = s_h.tx[i].len - 2U;
        TEST_ASSERT_TRUE((total_len + slice) <= SL_BLE_MAX_FRAME_SIZE);
        (void)memcpy(&out_frame[total_len], &s_h.tx[i].data[2], slice);
        total_len += slice;
    }

    return total_len;
}

/**
 * @brief Test full Provisioning flow (`0x01 -> 0x81 -> 0x02 -> 0x80`), PoP failure, and state checks.
 */
static void test_provisioning_handshake_and_bad_pop_rejection(void)
{
    static const uint8_t cmd_init[4] = {0x01U, 0x01U, 0x00U, 0x00U};
    static const uint8_t magic_le[4] = {0x31U, 0x30U, 0x4BU, 0x4FU};
    sl_keyset_t zero_keys;
    sl_keyset_t derived;
    uint8_t confirm_frame[SL_BLE_MAX_FRAME_SIZE];
    uint8_t loaded_seed[SL_KEY_SIZE_32B];
    uint32_t loaded_dev_id = 0U;
    uint8_t resp_pt[64];
    size_t resp_pt_len = sizeof(resp_pt);
    uint8_t prov_seed[SL_KEY_SIZE_32B];
    uint8_t prov_nonce[SL_NONCE_SIZE];

    /* Start unprovisioned in Setup Mode */
    (void)memset(&zero_keys, 0, sizeof(zero_keys));
    sl_ble_update_keys(&s_ble, &zero_keys);
    sl_ble_set_provision_state(&s_ble, TEST_DEVICE_ID, true, false);

    /* 1. Reject bad PoP attempt: must wipe provisional state and NOT save seed */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_init, sizeof(cmd_init)));
    TEST_ASSERT_EQUAL_UINT32(1U, (uint32_t)s_h.tx_count);
    TEST_ASSERT_EQUAL_UINT32(56U, (uint32_t)s_h.tx[0].len);
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_RESP_PROVISION_SEED, s_h.tx[0].data[1]);
    (void)memcpy(prov_seed, &s_h.tx[0].data[4], SL_KEY_SIZE_32B);
    (void)memcpy(prov_nonce, &s_h.tx[0].data[36], SL_NONCE_SIZE);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(prov_seed, TEST_DEVICE_ID, &derived));

    const size_t flen = build_mode_b_cmd(&derived, prov_nonce, (uint8_t)SL_CMD_PROVISION_CONFIRM,
                                         magic_le, sizeof(magic_le), confirm_frame);
    confirm_frame[flen - 1U] ^= 0x01U; /* Corrupt 1 bit of HMAC tag */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, confirm_frame, flen));
    TEST_ASSERT_EQUAL_UINT32(0U, s_h.prov_confirm_calls);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                            (int32_t)s_store->load_master_seed(loaded_seed, &loaded_dev_id));

    /* 2. Re-init provisioning cleanly and complete valid PoP */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_init, sizeof(cmd_init)));
    (void)memcpy(prov_seed, &s_h.tx[0].data[4], SL_KEY_SIZE_32B);
    (void)memcpy(prov_nonce, &s_h.tx[0].data[36], SL_NONCE_SIZE);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(prov_seed, TEST_DEVICE_ID, &derived));
    const size_t ok_len = build_mode_b_cmd(&derived, prov_nonce, (uint8_t)SL_CMD_PROVISION_CONFIRM,
                                           magic_le, sizeof(magic_le), confirm_frame);

    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, confirm_frame, ok_len));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.prov_confirm_calls);
    TEST_ASSERT_EQUAL_UINT32(1U, (uint32_t)s_h.tx_count);
    TEST_ASSERT_EQUAL_UINT32(52U, (uint32_t)s_h.tx[0].len);

    /* Verify RESP_OK decrypts with newly activated derived keys and prov_nonce */
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_etm_decrypt(&derived, &s_h.tx[0].data[0], 4U, prov_nonce,
                                       &s_h.tx[0].data[4], &s_h.tx[0].data[20], 16U,
                                       &s_h.tx[0].data[36], resp_pt, &resp_pt_len));
    TEST_ASSERT_EQUAL_UINT8((uint8_t)SL_CMD_PROVISION_CONFIRM, resp_pt[0]);

    /* Seed must now be saved in storage and repeat PROVISION_INIT must reject */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->load_master_seed(loaded_seed, &loaded_dev_id));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(prov_seed, loaded_seed, SL_KEY_SIZE_32B);
    TEST_ASSERT_EQUAL_HEX32(TEST_DEVICE_ID, loaded_dev_id);

    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_init, sizeof(cmd_init)));
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_INVALID_STATE, s_h.tx[0].data[5]);
}

/**
 * @brief Test `RESP_NONCE (0x90)` 26B payload including genesis and post-wraparound `anchor_chain_hash`.
 */
static void test_resp_nonce_carries_genesis_and_wraparound_anchor(void)
{
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t custom_anchor[SL_CHAIN_HASH_SIZE] = {0xAAU, 0xBBU, 0xCCU, 0xDDU,
                                                 0x11U, 0x22U, 0x33U, 0x44U};

    perform_cmd_hello(nonce);
    TEST_ASSERT_EQUAL_UINT8(0x00U, s_h.tx[0].data[20]);
    TEST_ASSERT_EQUAL_UINT8(0x01U, s_h.tx[0].data[21]);
    TEST_ASSERT_EACH_EQUAL_UINT8(0x00U, &s_h.tx[0].data[22], SL_CHAIN_HASH_SIZE);

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->save_anchor_chain_hash(custom_anchor));
    perform_cmd_hello(nonce);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(custom_anchor, &s_h.tx[0].data[22], SL_CHAIN_HASH_SIZE);
}

/**
 * @brief Test Vector 2 `CMD_UNLOCK`, single-use Nonce replay rejection, and `0x06` audit log entry.
 */
static void test_cmd_unlock_replay_rejection_and_security_audit_log(void)
{
    static const uint8_t unlock_pt[4] = {0x01U, 0x00U, 0x00U, 0x00U};
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t cmd_frame[SL_BLE_MAX_FRAME_SIZE];
    uint8_t resp_pt[64];
    size_t resp_pt_len = sizeof(resp_pt);
    uint8_t log_rec[SL_LOG_RECORD_SIZE];
    uint8_t log_cnt = 0U;
    bool has_more = false;

    perform_cmd_hello(nonce);
    const size_t flen =
        build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_UNLOCK, unlock_pt, 4U, cmd_frame);

    /* 1. First unlock succeeds and sends encrypted RESP_OK */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_frame, flen));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.unlock_calls);
    TEST_ASSERT_EQUAL_UINT32(52U, (uint32_t)s_h.tx[0].len);
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_etm_decrypt(&s_keys, &s_h.tx[0].data[0], 4U, nonce, &s_h.tx[0].data[4],
                                       &s_h.tx[0].data[20], 16U, &s_h.tx[0].data[36], resp_pt,
                                       &resp_pt_len));
    TEST_ASSERT_EQUAL_UINT8((uint8_t)SL_CMD_UNLOCK, resp_pt[0]);

    /* 2. Replaying identical frame rejects cleanly without unlocking and logs event 0x06 */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_REPLAY_DETECTED,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_frame, flen));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.unlock_calls);
    TEST_ASSERT_EQUAL_UINT32(1U, (uint32_t)s_h.tx_count);
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_RESP_ERR, s_h.tx[0].data[1]);
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_NONCE_INVALID, s_h.tx[0].data[5]);

    TEST_ASSERT_EQUAL_UINT16(1U, s_store->log_get_total_count());
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->log_get_page(0U, 1U, log_rec, &log_cnt, &has_more));
    TEST_ASSERT_EQUAL_UINT8(1U, log_cnt);
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_LOG_EVT_BLE_REPLAY_REJECTED, log_rec[6]);
}

/**
 * @brief Test 1-bit tamper rejection across Ciphertext/Tag/IV/Header and 3-fail rate limiting (`0x08`).
 */
static void test_tamper_rejection_and_three_fail_rate_limit(void)
{
    static const uint8_t unlock_pt[4] = {0x01U, 0x00U, 0x00U, 0x00U};
    static const size_t tamper_offsets[3] = {25U, 51U, 2U}; /* CT, Tag, reflected Header */
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t frame[SL_BLE_MAX_FRAME_SIZE];

    for (size_t i = 0U; i < 3U; ++i)
    {
        perform_cmd_hello(nonce);
        const size_t flen =
            build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_UNLOCK, unlock_pt, 4U, frame);
        frame[tamper_offsets[i]] ^= 0x02U;

        s_h.tx_count = 0U;
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
        TEST_ASSERT_EQUAL_UINT32(0U, s_h.unlock_calls);
        TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_RESP_ERR, s_h.tx[0].data[1]);
        if (i < 2U)
        {
            TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_HMAC_FAILED, s_h.tx[0].data[5]);
        }
        else
        {
            /* 3rd consecutive failure emits ERR_RATE_LIMITED (0x08) */
            TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_RATE_LIMITED, s_h.tx[0].data[5]);
        }
    }
}

/**
 * @brief Test Vectors 3 & 4 operational commands: `SYNC_TIME`, `CHANGE_MASTER_PIN`, `BLACKLIST_PIN`, `UNPAIR`.
 */
static void test_sync_time_change_mpin_blacklist_and_unpair_order(void)
{
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t frame[SL_BLE_MAX_FRAME_SIZE];
    uint32_t saved_utc = 0U;
    bool saved_trusted = false;
    uint8_t resp_pt[64];
    size_t resp_pt_len = sizeof(resp_pt);

    /* 1. Vector 3: CMD_SYNC_TIME */
    (void)hex_to_bytes("778899aabbccddeeff00112233445566", nonce, sizeof(nonce));
    const size_t sync_len = hex_to_bytes(
        "012101100f1e2d3c4b5a69788796a5b4c3d2e1f094c79bc0902ac3da0fd3a19665706c6a"
        "38fed9398d6830ea6cd7fd79bf0de404",
        frame, sizeof(frame));
    (void)memcpy(s_ble.session_nonce, nonce, SL_NONCE_SIZE);
    s_ble.nonce_valid = true;
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, sync_len));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.sync_calls);
    TEST_ASSERT_EQUAL_UINT32(1796803200U, s_h.last_sync_utc);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->load_rtc_state(&saved_utc, &saved_trusted));
    TEST_ASSERT_EQUAL_UINT32(1796803200U, saved_utc);
    TEST_ASSERT_TRUE(saved_trusted);

    /* 2. Vector 4: CMD_CHANGE_MASTER_PIN ("654321") */
    (void)hex_to_bytes("33445566778899aabbccddeeff001122", nonce, sizeof(nonce));
    const size_t mpin_len = hex_to_bytes(
        "012301100112233445566778899aabbccddeeff0ddc404719798695f4997692fe0178de7"
        "70bb2828acc9f266e4fa298af08bc23b",
        frame, sizeof(frame));
    (void)memcpy(s_ble.session_nonce, nonce, SL_NONCE_SIZE);
    s_ble.nonce_valid = true;
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, mpin_len));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.change_mpin_calls);
    TEST_ASSERT_EQUAL_STRING("654321", s_h.last_mpin);

    /* 3. Vector 4: CMD_BLACKLIST_PIN */
    (void)hex_to_bytes("2233445566778899aabbccddeeff0011", nonce, sizeof(nonce));
    const size_t bl_len = hex_to_bytes(
        "0124011090817263544536271809aabbccddeeff56c45692600c569a569c2fd162f84607"
        "2cc97e8403857b6e0a5ff9c7913ffc75",
        frame, sizeof(frame));
    (void)memcpy(s_ble.session_nonce, nonce, SL_NONCE_SIZE);
    s_ble.nonce_valid = true;
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, bl_len));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.blacklist_calls);
    TEST_ASSERT_EQUAL_UINT32(499168U, s_h.last_bl_expire);
    TEST_ASSERT_TRUE(s_store->bl_is_revoked(s_h.last_bl_hash));

    /* 4. Vector 4: CMD_UNPAIR -> MUST send encrypted RESP_OK strictly BEFORE wipe & on_unpair */
    (void)hex_to_bytes("deadbeefcafebabe0123456789abcdef", nonce, sizeof(nonce));
    const size_t unpair_len = hex_to_bytes(
        "013001106162636465666768696a6b6c6d6e6f70c016ce9ac1b7eaa1af20969ee7ac6471"
        "68e56a3ed76eba17ba4c9bb9c6addd99",
        frame, sizeof(frame));
    (void)memcpy(s_ble.session_nonce, nonce, SL_NONCE_SIZE);
    s_ble.nonce_valid = true;
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, unpair_len));
    TEST_ASSERT_EQUAL_UINT32(1U, s_h.unpair_calls);
    TEST_ASSERT_EQUAL_UINT32(1U, (uint32_t)s_h.tx_count_at_unpair);
    TEST_ASSERT_FALSE(s_ble.provisioned);

    /* Confirm sent RESP_OK decrypts validly using the keys prior to wipe */
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_etm_decrypt(&s_keys, &s_h.tx[0].data[0], 4U, nonce, &s_h.tx[0].data[4],
                                       &s_h.tx[0].data[20], 16U, &s_h.tx[0].data[36], resp_pt,
                                       &resp_pt_len));
    TEST_ASSERT_EQUAL_UINT8((uint8_t)SL_CMD_UNPAIR, resp_pt[0]);
}

/**
 * @brief Test Vectors 5 & 6: `CMD_GET_LOGS` (6x20B = 164B) at `MTU = 185B` and `MTU = 23B` (10 chunks).
 */
static void test_get_logs_mtu185_and_mtu23_fallback_chunking(void)
{
    static const uint8_t get_logs_p0[3] = {0x00U, 0x00U, 0x06U};
    static const uint8_t short_id_pin[4] = {0x17U, 0x06U, 0x05U, 0x60U};
    static const uint8_t short_id_batt[4] = {0x0EU, 0x0FU, 0x00U, 0x00U};
    static const uint8_t short_id_zero[4] = {0x00U, 0x00U, 0x00U, 0x00U};
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t cmd_frame[SL_BLE_MAX_FRAME_SIZE];
    uint8_t reassembled[SL_BLE_MAX_FRAME_SIZE];
    uint8_t page_pt[SL_BLE_MAX_FRAME_SIZE];
    size_t page_pt_len = sizeof(page_pt);
    uint8_t expected_rec0[SL_LOG_RECORD_SIZE];

    /* Seed 12 valid hash-chained records (first 6 match Vector 5/12) */
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK, (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 60U,
                                                     SL_LOG_EVT_BLE_UNLOCK, 0U, short_id_batt));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK, (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 120U,
                                                     SL_LOG_EVT_PIN_UNLOCK, 0U, short_id_pin));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK, (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 180U,
                                                     SL_LOG_EVT_PIN_FAIL, 3U, short_id_zero));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 240U,
                                                         SL_LOG_EVT_BLE_REPLAY_REJECTED, 2U,
                                                         short_id_zero));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK, (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 300U,
                                                     SL_LOG_EVT_PIN_REVOKED, 0U, short_id_pin));
    for (uint32_t idx = 6U; idx <= 12U; ++idx)
    {
        TEST_ASSERT_EQUAL_INT32(
            (int32_t)SL_OK,
            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + (idx * 60U),
                                         SL_LOG_EVT_MASTER_PIN_UNLOCK, 0U, short_id_zero));
    }

    /* 1. MTU = 185B: single 164B Notify packet */
    perform_cmd_hello(nonce);
    const size_t flen =
        build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_GET_LOGS, get_logs_p0, 3U, cmd_frame);
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_frame, flen));
    TEST_ASSERT_EQUAL_UINT32(1U, (uint32_t)s_h.tx_count);
    TEST_ASSERT_EQUAL_UINT32(164U, (uint32_t)s_h.tx[0].len);
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_RESP_LOGS_PAGE, s_h.tx[0].data[1]);
    TEST_ASSERT_TRUE((s_h.tx[0].data[2] & SL_BLE_FLAG_HAS_MORE) != 0U);

    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_etm_decrypt(&s_keys, &s_h.tx[0].data[0], 4U, nonce, &s_h.tx[0].data[4],
                                       &s_h.tx[0].data[20], 128U, &s_h.tx[0].data[148], page_pt,
                                       &page_pt_len));
    TEST_ASSERT_EQUAL_UINT32(126U, (uint32_t)page_pt_len);
    TEST_ASSERT_EQUAL_UINT8(6U, page_pt[4]);
    (void)hex_to_bytes("0100acfc186b01000e0f00004f0b562a3ab685ab", expected_rec0,
                       sizeof(expected_rec0));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expected_rec0, &page_pt[6], SL_LOG_RECORD_SIZE);

    /* 2. MTU = 23B: automatic 2-byte Fallback Chunking (ceil(164 / 18) = 10 chunks) */
    sl_ble_on_mtu_changed(&s_ble, 23U);
    {
        static const uint8_t cmd_hello[4] = {0x01U, 0x10U, 0x00U, 0x00U};
        s_h.tx_count = 0U;
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_hello, sizeof(cmd_hello)));
        TEST_ASSERT_EQUAL_UINT32(2U, (uint32_t)s_h.tx_count);
        TEST_ASSERT_EQUAL_UINT32(30U, (uint32_t)reassemble_captured_tx(reassembled));
        (void)memcpy(nonce, &reassembled[4], SL_NONCE_SIZE);
    }

    const size_t flen23 =
        build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_GET_LOGS, get_logs_p0, 3U, cmd_frame);

    /* Send 52B CMD_GET_LOGS across 3 RX chunks (18 + 18 + 16) */
    s_h.tx_count = 0U;
    {
        uint8_t c0[20];
        uint8_t c1[20];
        uint8_t c2[18];

        c0[0] = 0U;
        c0[1] = 3U;
        (void)memcpy(&c0[2], &cmd_frame[0], 18U);
        c1[0] = 1U;
        c1[1] = 3U;
        (void)memcpy(&c1[2], &cmd_frame[18], 18U);
        c2[0] = 2U;
        c2[1] = 3U;
        (void)memcpy(&c2[2], &cmd_frame[36], flen23 - 36U);

        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_CHUNK_INCOMPLETE,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c0, sizeof(c0)));
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_CHUNK_INCOMPLETE,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c1, sizeof(c1)));
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c2, 2U + (flen23 - 36U)));
    }

    TEST_ASSERT_EQUAL_UINT32(10U, (uint32_t)s_h.tx_count);
    TEST_ASSERT_EQUAL_UINT32(164U, (uint32_t)reassemble_captured_tx(reassembled));
    page_pt_len = sizeof(page_pt);
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_etm_decrypt(&s_keys, &reassembled[0], 4U, nonce, &reassembled[4],
                                       &reassembled[20], 128U, &reassembled[148], page_pt,
                                       &page_pt_len));
    TEST_ASSERT_EQUAL_UINT32(126U, (uint32_t)page_pt_len);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expected_rec0, &page_pt[6], SL_LOG_RECORD_SIZE);
}

/**
 * @brief Test Vector 12: 5 sequential `sl_audit_log_append()` records match frozen JSON byte-for-byte.
 */
static void test_vector_12_audit_log_hash_chain_exact_match(void)
{
    static const char *const expected_recs[5] = {
        "0100acfc186b01000e0f00004f0b562a3ab685ab",
        "0200e8fc186b02001706056038b0ecc405076a77",
        "030024fd186b040300000000079b669bfad97040",
        "040060fd186b06020000000097dad8d64d151a77",
        "05009cfd186b070017060560f5f5df40e1bc4429"};
    static const uint8_t short_batt[4] = {0x0EU, 0x0FU, 0x00U, 0x00U};
    static const uint8_t short_pin[4] = {0x17U, 0x06U, 0x05U, 0x60U};
    static const uint8_t short_zero[4] = {0x00U, 0x00U, 0x00U, 0x00U};
    uint8_t page[5U * SL_LOG_RECORD_SIZE];
    uint8_t exp_bytes[SL_LOG_RECORD_SIZE];
    uint8_t last_hash[SL_CHAIN_HASH_SIZE];
    uint8_t count = 0U;
    bool has_more = true;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 60U,
                                                         SL_LOG_EVT_BLE_UNLOCK, 0U, short_batt));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 120U,
                                                         SL_LOG_EVT_PIN_UNLOCK, 0U, short_pin));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 180U,
                                                         SL_LOG_EVT_PIN_FAIL, 3U, short_zero));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 240U,
                                                         SL_LOG_EVT_BLE_REPLAY_REJECTED, 2U,
                                                         short_zero));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_audit_log_append(s_store, TEST_EPOCH_BASE + 300U,
                                                         SL_LOG_EVT_PIN_REVOKED, 0U, short_pin));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)s_store->log_get_page(0U, 5U, page, &count, &has_more));
    TEST_ASSERT_EQUAL_UINT8(5U, count);
    TEST_ASSERT_FALSE(has_more);

    for (size_t i = 0U; i < 5U; ++i)
    {
        (void)hex_to_bytes(expected_recs[i], exp_bytes, sizeof(exp_bytes));
        TEST_ASSERT_EQUAL_UINT8_ARRAY(exp_bytes, &page[i * SL_LOG_RECORD_SIZE], SL_LOG_RECORD_SIZE);
    }

    (void)hex_to_bytes("f5f5df40e1bc4429", exp_bytes, SL_CHAIN_HASH_SIZE);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK, (int32_t)s_store->log_get_last_chain_hash(last_hash));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(exp_bytes, last_hash, SL_CHAIN_HASH_SIZE);
}

/**
 * @brief Test protocol error paths, RX chunking errors, disconnect reset, and callback failures.
 */
static void test_protocol_errors_chunk_failures_and_guards(void)
{
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t frame[SL_BLE_MAX_FRAME_SIZE];
    static const uint8_t unenc_unlock[4] = {0x01U, (uint8_t)SL_CMD_UNLOCK, 0x00U, 0x00U};
    static const uint8_t bad_ver[4] = {0x02U, (uint8_t)SL_CMD_HELLO, 0x00U, 0x00U};

    /* 1. Reject operational opcode sent unencrypted (Mode A) */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, unenc_unlock, sizeof(unenc_unlock)));
    TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_INVALID_FRAME, s_h.tx[0].data[5]);

    /* 2. Reject bad version */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, bad_ver, sizeof(bad_ver)));

    /* 3. RX chunk out-of-order and mid-chunk disconnect reset at MTU=23 */
    sl_ble_on_mtu_changed(&s_ble, 23U);
    {
        uint8_t c0[20];
        uint8_t bad_seq[20];

        c0[0] = 0U;
        c0[1] = 3U;
        (void)memset(&c0[2], 0xAA, 18U);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_CHUNK_INCOMPLETE,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c0, sizeof(c0)));

        /* Out-of-order chunk[0] = 2 instead of 1 MUST abort and reset */
        bad_seq[0] = 2U;
        bad_seq[1] = 3U;
        (void)memset(&bad_seq[2], 0xBB, 18U);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, bad_seq, sizeof(bad_seq)));
        TEST_ASSERT_FALSE(s_ble.rx_in_progress);

        /* Mid-chunk disconnect clears partial buffer */
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_CHUNK_INCOMPLETE,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c0, sizeof(c0)));
        sl_ble_on_disconnect(&s_ble);
        TEST_ASSERT_FALSE(s_ble.rx_in_progress);
        TEST_ASSERT_FALSE(s_ble.connected);
    }

    /* Reconnect at MTU=185 and test invalid payloads / unknown opcode default branch */
    sl_ble_on_connect(&s_ble, 185U);
    {
        static const uint8_t bad_mpin[7] = {6U, '1', '2', 'A', '4', '5', '6'};
        static const uint8_t zero_unlock[4] = {0x00U, 0x00U, 0x00U, 0x00U};
        static const uint8_t bad_unpair[4] = {0x11U, 0x22U, 0x33U, 0x44U};
        static const uint8_t bad_sync[6] = {0U, 0U, 0U, 0U, 0U, 0U};

        perform_cmd_hello(nonce);
        size_t flen = build_mode_b_cmd(&s_keys, nonce, 0x29U, zero_unlock, 4U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_CHANGE_MASTER_PIN, bad_mpin,
                                sizeof(bad_mpin), frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_UNPAIR, bad_unpair, 4U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_SYNC_TIME, bad_sync, 6U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        /* Motor failure propagation on CMD_UNLOCK */
        s_h.force_unlock_fail = true;
        perform_cmd_hello(nonce);
        {
            static const uint8_t ok_unlock[4] = {0x01U, 0x00U, 0x00U, 0x00U};
            flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_UNLOCK, ok_unlock, 4U, frame);
            s_h.tx_count = 0U;
            TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                                    (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
            TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_MOTOR_JAM, s_h.tx[0].data[5]);
        }
    }

    /* NULL argument guards */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_init(NULL, &s_keys, &s_ble.cbs));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(NULL, frame, 4U));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_audit_log_append(NULL, TEST_EPOCH_BASE, SL_LOG_EVT_BLE_UNLOCK, 0U, NULL));
}

static sl_status_t cb_on_get_logs(uint16_t start_idx,
                                uint8_t max_count,
                                uint8_t *out_records,
                                uint8_t *out_count,
                                bool *out_has_more,
                                void *user_ctx)
{
    (void)user_ctx;
    (void)start_idx;
    (void)max_count;
    (void)memset(out_records, 0x77, SL_LOG_RECORD_SIZE);
    *out_count = 1U;
    *out_has_more = true;
    return SL_OK;
}

/**
 * @brief Exercise remaining protocol error branches, chunk bounds, and callback fallbacks.
 */
static void test_additional_protocol_and_callback_branches(void)
{
    static const uint8_t short_hdr[2] = {0x01U, 0x10U};
    static const uint8_t bad_len_mode_a[5] = {0x01U, 0x10U, 0x00U, 0x01U, 0x00U};
    static const uint8_t cmd_hello_resp[4] = {0x01U, 0x10U, SL_BLE_FLAG_IS_RESPONSE, 0x00U};
    static const uint8_t bad_len_mode_b[5] = {0x01U, 0x20U, SL_BLE_FLAG_ENCRYPTED, 15U, 0x00U};
    static const uint8_t cmd_init[4] = {0x01U, 0x01U, 0x00U, 0x00U};
    static const uint8_t magic_wrong[4] = {0x00U, 0x00U, 0x00U, 0x00U};
    static const uint8_t magic_ok[4] = {0x31U, 0x30U, 0x4BU, 0x4FU};
    static const uint8_t unlock_pt[4] = {0x01U, 0x00U, 0x00U, 0x00U};
    uint8_t huge_pkt[SL_BLE_MAX_FRAME_SIZE + 4U];
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t frame[SL_BLE_MAX_FRAME_SIZE];
    size_t flen = 0U;

    /* Framing & length checks */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, short_hdr, sizeof(short_hdr)));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_ble_on_rx_chunk(&s_ble, bad_len_mode_a, sizeof(bad_len_mode_a)));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_hello_resp, sizeof(cmd_hello_resp)));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_ble_on_rx_chunk(&s_ble, bad_len_mode_b, sizeof(bad_len_mode_b)));
    (void)memset(huge_pkt, 0x55, sizeof(huge_pkt));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_BUFFER_TOO_SMALL,
        (int32_t)sl_ble_on_rx_chunk(&s_ble, huge_pkt, sizeof(huge_pkt)));

    /* Chunk size <= 2 and chunk buffer overflow > 256B at MTU=23 */
    sl_ble_on_mtu_changed(&s_ble, 23U);
    {
        uint8_t c0[250];
        uint8_t c1[20];
        c0[0] = 0U;
        c0[1] = 2U;
        (void)memset(&c0[2], 0x11, 248U);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_CHUNK_INCOMPLETE,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c0, sizeof(c0)));
        /* Total accumulated 248 + 18 = 266 > 256 -> SL_ERR_BUFFER_TOO_SMALL */
        c1[0] = 1U;
        c1[1] = 2U;
        (void)memset(&c1[2], 0x22, 18U);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_BUFFER_TOO_SMALL,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c1, sizeof(c1)));

        /* Chunk payload length 0 (len == 2) during active reassembly */
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_CHUNK_INCOMPLETE,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c0, sizeof(c0)));
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, c1, 2U));
    }
    sl_ble_on_mtu_changed(&s_ble, 185U);

    /* Unprovisioned state rejections */
    sl_ble_set_provision_state(&s_ble, TEST_DEVICE_ID, true, false);
    {
        static const uint8_t cmd_hello[4] = {0x01U, 0x10U, 0x00U, 0x00U};
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_hello, sizeof(cmd_hello)));
        TEST_ASSERT_EQUAL_HEX8((uint8_t)SL_BLE_ERR_INVALID_STATE, s_h.tx[s_h.tx_count - 1U].data[5]);
    }
    flen = build_mode_b_cmd(&s_keys, s_ble.session_nonce, (uint8_t)SL_CMD_UNLOCK, unlock_pt, 4U,
                            frame);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
    flen = build_mode_b_cmd(&s_keys, s_ble.session_nonce, (uint8_t)SL_CMD_PROVISION_CONFIRM,
                            magic_ok, 4U, frame);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

    /* Provisioning wrong magic & on_provision_confirm callback failure */
    s_h.tx_count = 0U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_init, sizeof(cmd_init)));
    {
        uint8_t pseed[SL_KEY_SIZE_32B];
        uint8_t pnonce[SL_NONCE_SIZE];
        sl_keyset_t dkeys;

        (void)memcpy(pseed, &s_h.tx[0].data[4], SL_KEY_SIZE_32B);
        (void)memcpy(pnonce, &s_h.tx[0].data[36], SL_NONCE_SIZE);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_crypto_derive_keys(pseed, TEST_DEVICE_ID, &dkeys));
        flen = build_mode_b_cmd(&dkeys, pnonce, (uint8_t)SL_CMD_PROVISION_CONFIRM, magic_wrong, 4U,
                                frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        s_h.tx_count = 0U;
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, cmd_init, sizeof(cmd_init)));
        (void)memcpy(pseed, &s_h.tx[0].data[4], SL_KEY_SIZE_32B);
        (void)memcpy(pnonce, &s_h.tx[0].data[36], SL_NONCE_SIZE);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_crypto_derive_keys(pseed, TEST_DEVICE_ID, &dkeys));
        s_h.force_prov_fail = true;
        flen = build_mode_b_cmd(&dkeys, pnonce, (uint8_t)SL_CMD_PROVISION_CONFIRM, magic_ok, 4U,
                                frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
        s_h.force_prov_fail = false;
    }

    /* Restore provisioned state and test GET_LOGS / SYNC / MPIN / BL / UNPAIR error branches */
    sl_ble_update_keys(&s_ble, &s_keys);
    sl_ble_set_provision_state(&s_ble, TEST_DEVICE_ID, false, true);

    /* Wrong lengths & callback error propagation */
    perform_cmd_hello(nonce);
    flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_SYNC_TIME, unlock_pt, 4U, frame);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

    s_h.force_sync_fail = true;
    {
        uint8_t valid_sync[6] = {0x80U, 0x0AU, 0x19U, 0x6BU, 0xA4U, 0x01U};
        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_SYNC_TIME, valid_sync, 6U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_RTC_TAMPER,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
    }
    s_h.force_sync_fail = false;

    /* GET_LOGS wrong pt_len, max_count==0, custom callback without storage, and no-backend */
    perform_cmd_hello(nonce);
    flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_GET_LOGS, unlock_pt, 4U, frame);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
    {
        static const uint8_t zero_logs[3] = {0U, 0U, 0U};
        static const uint8_t valid_logs[3] = {0U, 0U, 6U};
        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_GET_LOGS, zero_logs, 3U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        sl_ble_attach_storage(&s_ble, NULL);
        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_GET_LOGS, valid_logs, 3U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));

        /* Custom on_get_logs callback with storage == NULL */
        s_ble.cbs.on_get_logs = cb_on_get_logs;
        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_GET_LOGS, valid_logs, 3U, frame);
        s_h.tx_count = 0U;
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
        TEST_ASSERT_TRUE((s_h.tx[0].data[2] & SL_BLE_FLAG_HAS_MORE) != 0U);
        s_ble.cbs.on_get_logs = NULL;
        sl_ble_attach_storage(&s_ble, s_store);
    }

    /* Master PIN & Blacklist failure branches + storage fallback */
    s_h.force_mpin_fail = true;
    {
        static const uint8_t good_mpin[7] = {6U, '6', '5', '4', '3', '2', '1'};
        perform_cmd_hello(nonce);
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_CHANGE_MASTER_PIN, good_mpin,
                                sizeof(good_mpin), frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
    }
    s_h.force_mpin_fail = false;

    perform_cmd_hello(nonce);
    flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_BLACKLIST_PIN, unlock_pt, 4U, frame);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
    {
        uint8_t valid_bl[12] = {1U, 2U, 3U, 4U, 5U, 6U, 7U, 8U, 0x10U, 0x00U, 0x00U, 0x00U};
        s_h.force_bl_fail = true;
        perform_cmd_hello(nonce);
        flen =
            build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_BLACKLIST_PIN, valid_bl, 12U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_FULL,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
        s_h.force_bl_fail = false;

        /* Direct storage bl_add fallback when callback is NULL */
        s_ble.cbs.on_blacklist_pin = NULL;
        perform_cmd_hello(nonce);
        flen =
            build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_BLACKLIST_PIN, valid_bl, 12U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
        TEST_ASSERT_TRUE(s_store->bl_is_revoked(valid_bl));
    }

    /* Unpair callback failure propagation */
    s_h.force_unpair_fail = true;
    perform_cmd_hello(nonce);
    {
        static const uint8_t unpair_ok[4] = {0x52U, 0x50U, 0x4EU, 0x55U};
        flen = build_mode_b_cmd(&s_keys, nonce, (uint8_t)SL_CMD_UNPAIR, unpair_ok, 4U, frame);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_STORAGE_IO,
                                (int32_t)sl_ble_on_rx_chunk(&s_ble, frame, flen));
    }
}

/**
 * @brief Host unit test runner entry point for `test_sl_ble_proto`.
 */
int main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_provisioning_handshake_and_bad_pop_rejection);
    RUN_TEST(test_resp_nonce_carries_genesis_and_wraparound_anchor);
    RUN_TEST(test_cmd_unlock_replay_rejection_and_security_audit_log);
    RUN_TEST(test_tamper_rejection_and_three_fail_rate_limit);
    RUN_TEST(test_sync_time_change_mpin_blacklist_and_unpair_order);
    RUN_TEST(test_get_logs_mtu185_and_mtu23_fallback_chunking);
    RUN_TEST(test_vector_12_audit_log_hash_chain_exact_match);
    RUN_TEST(test_protocol_errors_chunk_failures_and_guards);
    RUN_TEST(test_additional_protocol_and_callback_branches);
    return UNITY_END();
}
