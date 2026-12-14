/**
 * @file test_sl_crypto.c
 * @brief Host unit test suite for the SmartLock cryptographic primitive module (`sl_crypto`).
 *
 * @note Validates HKDF-SHA256 key separation, HMAC-SHA256, Encrypt-then-MAC (AES-128-CBC +
 *       PKCS#7 + HMAC-SHA256), PBKDF2-HMAC-SHA256, CSPRNG generation, constant-time byte
 *       comparison, 1-bit tamper resistance, invalid PKCS#7 padding rejection, and boundary
 *       conditions against frozen JSON test vectors in `tests/vectors/crypto_vectors_v1.json`.
 */

#include "unity.h"
#include "sl_crypto.h"
#include "mbedtls/aes.h"
#include <string.h>

/** @brief Fixed AES-128 block size in bytes used by CBC fixtures. */
#define TEST_AES_BLOCK_SIZE (16U)

/** @brief Standard BLE frame header size in bytes (`Ver|Cmd|Flags|Len`). */
#define TEST_BLE_HEADER_SIZE (4U)

/** @brief Fixed total size in bytes of a 1-block Encrypt-then-MAC BLE frame. */
#define TEST_ETM_FRAME_52B (52U)

/** @brief Maximum plaintext/ciphertext scratch buffer capacity for test vectors. */
#define TEST_MAX_PAYLOAD_LEN (256U)

/** @brief Non-zero sentinel byte used to detect unauthenticated plaintext leaks. */
#define TEST_SENTINEL_BYTE (0xA5U)

/** @brief Master Seed from Vector 1 (`tests/vectors/crypto_vectors_v1.json`). */
static const char *const VEC01_MASTER_SEED_HEX =
    "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";

/** @brief 32-bit lock identifier from Vector 1 (`0xA1B2C3D4`). */
static const uint32_t VEC01_DEVICE_ID = 2712847316U;

/**
 * @brief Unity per-test setup hook (no dynamic state required).
 */
void setUp(void)
{
}

/**
 * @brief Unity per-test teardown hook (no dynamic state required).
 */
void tearDown(void)
{
}

/**
 * @brief Convert a single ASCII hexadecimal digit character to its 4-bit value.
 *
 * @param[in] ch  ASCII character (`'0'..'9'`, `'a'..'f'`, or `'A'..'F'`).
 *
 * @return 4-bit value (`0..15`) on valid hex digit, or `0xFFU` on invalid input.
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
 * @brief Decode an even-length hexadecimal C string into a byte array.
 *
 * @param[in]  hex_str  NUL-terminated hexadecimal string.
 * @param[out] out_buf  Destination buffer receiving decoded bytes.
 * @param[in]  max_len  Capacity of `out_buf` in bytes.
 *
 * @return Exact number of decoded bytes written into `out_buf`.
 */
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

/**
 * @brief Derive the frozen Vector 1 keyset (`K_ENC`, `K_MAC`, `K_PIN`) into `out_keys`.
 *
 * @param[out] out_keys  Destination `sl_keyset_t` structure populated via HKDF-SHA256.
 */
static void derive_vector_01_keys(sl_keyset_t *out_keys)
{
    uint8_t master_seed[SL_KEY_SIZE_32B];
    const size_t seed_len = hex_to_bytes(VEC01_MASTER_SEED_HEX, master_seed, sizeof(master_seed));

    TEST_ASSERT_EQUAL_UINT32(SL_KEY_SIZE_32B, (uint32_t)seed_len);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(master_seed, VEC01_DEVICE_ID, out_keys));
}

/**
 * @brief Encrypt already-padded plaintext blocks with AES-128-CBC and append a valid EtM tag.
 *
 * @note Used strictly by negative padding-oracle tests to construct ciphertexts whose HMAC
 *       authenticates legitimately while the decrypted final block carries invalid PKCS#7 bytes.
 *
 * @param[in]  keys        Keyset providing `k_enc` and `k_mac`.
 * @param[in]  header      4-byte BLE frame header.
 * @param[in]  nonce       16-byte session nonce.
 * @param[in]  iv          16-byte AES-CBC initialization vector.
 * @param[in]  raw_padded  Pre-padded plaintext buffer (`raw_len` must be a non-zero multiple of 16).
 * @param[in]  raw_len     Byte length of `raw_padded`.
 * @param[out] out_ct      Output buffer receiving `raw_len` ciphertext bytes.
 * @param[out] out_tag     16-byte output buffer receiving truncated HMAC-SHA256 tag.
 */
static void craft_etm_frame_raw_padded(const sl_keyset_t *keys,
                                       const uint8_t header[TEST_BLE_HEADER_SIZE],
                                       const uint8_t nonce[SL_NONCE_SIZE],
                                       const uint8_t iv[SL_IV_SIZE],
                                       const uint8_t *raw_padded,
                                       size_t raw_len,
                                       uint8_t *out_ct,
                                       uint8_t out_tag[SL_MAC_TAG_SIZE])
{
    mbedtls_aes_context aes_ctx;
    uint8_t iv_work[SL_IV_SIZE];
    uint8_t mac_input[TEST_BLE_HEADER_SIZE + SL_NONCE_SIZE + SL_IV_SIZE + TEST_MAX_PAYLOAD_LEN];
    uint8_t full_mac[SL_KEY_SIZE_32B];
    size_t offset = 0U;

    TEST_ASSERT_TRUE((raw_len >= TEST_AES_BLOCK_SIZE) && ((raw_len % TEST_AES_BLOCK_SIZE) == 0U));
    TEST_ASSERT_TRUE(raw_len <= TEST_MAX_PAYLOAD_LEN);

    (void)memcpy(iv_work, iv, SL_IV_SIZE);
    mbedtls_aes_init(&aes_ctx);
    TEST_ASSERT_EQUAL_INT32(0, mbedtls_aes_setkey_enc(&aes_ctx, keys->k_enc, 128U));
    TEST_ASSERT_EQUAL_INT32(0, mbedtls_aes_crypt_cbc(&aes_ctx, MBEDTLS_AES_ENCRYPT, raw_len,
                                                     iv_work, raw_padded, out_ct));
    mbedtls_aes_free(&aes_ctx);

    (void)memcpy(&mac_input[offset], header, TEST_BLE_HEADER_SIZE);
    offset += TEST_BLE_HEADER_SIZE;
    (void)memcpy(&mac_input[offset], nonce, SL_NONCE_SIZE);
    offset += SL_NONCE_SIZE;
    (void)memcpy(&mac_input[offset], iv, SL_IV_SIZE);
    offset += SL_IV_SIZE;
    (void)memcpy(&mac_input[offset], out_ct, raw_len);
    offset += raw_len;

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_hmac_sha256(keys->k_mac, SL_KEY_SIZE_32B,
                                                           mac_input, offset, full_mac));
    (void)memcpy(out_tag, full_mac, SL_MAC_TAG_SIZE);
}

/**
 * @brief Verify a single frozen Encrypt-then-MAC test vector using `sl_crypto_etm_decrypt`.
 *
 * @param[in] keys          Derived session keys (`k_enc`, `k_mac`).
 * @param[in] nonce_hex     32-char hex session nonce.
 * @param[in] hdr_hex       8-char hex BLE frame header.
 * @param[in] iv_hex        32-char hex AES-CBC IV.
 * @param[in] ct_hex        Hex string of ciphertext.
 * @param[in] tag_hex       32-char hex truncated HMAC tag.
 * @param[in] expected_hex  Hex string of expected unpadded plaintext.
 */
static void assert_etm_vector_decrypt(const sl_keyset_t *keys,
                                      const char *nonce_hex,
                                      const char *hdr_hex,
                                      const char *iv_hex,
                                      const char *ct_hex,
                                      const char *tag_hex,
                                      const char *expected_hex)
{
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t header[TEST_BLE_HEADER_SIZE];
    uint8_t iv[SL_IV_SIZE];
    uint8_t ct[TEST_MAX_PAYLOAD_LEN];
    uint8_t tag[SL_MAC_TAG_SIZE];
    uint8_t expected_pt[TEST_MAX_PAYLOAD_LEN];
    uint8_t out_pt[TEST_MAX_PAYLOAD_LEN];
    size_t ct_len = 0U;
    size_t expected_len = 0U;
    size_t out_pt_len = sizeof(out_pt);

    TEST_ASSERT_EQUAL_UINT32(SL_NONCE_SIZE, (uint32_t)hex_to_bytes(nonce_hex, nonce, sizeof(nonce)));
    TEST_ASSERT_EQUAL_UINT32(TEST_BLE_HEADER_SIZE,
                             (uint32_t)hex_to_bytes(hdr_hex, header, sizeof(header)));
    TEST_ASSERT_EQUAL_UINT32(SL_IV_SIZE, (uint32_t)hex_to_bytes(iv_hex, iv, sizeof(iv)));
    ct_len = hex_to_bytes(ct_hex, ct, sizeof(ct));
    TEST_ASSERT_EQUAL_UINT32(SL_MAC_TAG_SIZE, (uint32_t)hex_to_bytes(tag_hex, tag, sizeof(tag)));
    expected_len = hex_to_bytes(expected_hex, expected_pt, sizeof(expected_pt));

    (void)memset(out_pt, (int)TEST_SENTINEL_BYTE, sizeof(out_pt));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_etm_decrypt(keys, header, sizeof(header), nonce, iv,
                                                           ct, ct_len, tag, out_pt, &out_pt_len));
    TEST_ASSERT_EQUAL_UINT32((uint32_t)expected_len, (uint32_t)out_pt_len);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expected_pt, out_pt, (uint32_t)expected_len);
}

/**
 * @brief Test Vector 1: HKDF-SHA256 key derivation (`K_ENC`, `K_MAC`, `K_PIN`) and arg validation.
 */
static void test_vector_01_hkdf_derive_keys(void)
{
    sl_keyset_t keys;
    sl_keyset_t other_keys;
    uint8_t master_seed[SL_KEY_SIZE_32B];
    uint8_t exp_enc[SL_KEY_SIZE_16B];
    uint8_t exp_mac[SL_KEY_SIZE_32B];
    uint8_t exp_pin[SL_KEY_SIZE_32B];

    (void)hex_to_bytes(VEC01_MASTER_SEED_HEX, master_seed, sizeof(master_seed));
    (void)hex_to_bytes("21485a788c20045a51c987ca7639e8ca", exp_enc, sizeof(exp_enc));
    (void)hex_to_bytes("354999cfd0d52547e5037d23ae35c087bab2134308d69e9529b2f7cf56d6e94a",
                       exp_mac, sizeof(exp_mac));
    (void)hex_to_bytes("5ac9c5a31bbd621fcea2038dc569f5d1d8d3f592c112026f5574975dcc32082f",
                       exp_pin, sizeof(exp_pin));

    (void)memset(&keys, 0, sizeof(keys));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(master_seed, VEC01_DEVICE_ID, &keys));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(exp_enc, keys.k_enc, SL_KEY_SIZE_16B);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(exp_mac, keys.k_mac, SL_KEY_SIZE_32B);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(exp_pin, keys.k_pin, SL_KEY_SIZE_32B);

    /* Changing Big-Endian device_id salt must yield domain-separated keys */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_derive_keys(master_seed, VEC01_DEVICE_ID + 1U,
                                                           &other_keys));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(keys.k_enc, other_keys.k_enc, SL_KEY_SIZE_16B));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(keys.k_mac, other_keys.k_mac, SL_KEY_SIZE_32B));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(keys.k_pin, other_keys.k_pin, SL_KEY_SIZE_32B));

    /* NULL argument checks */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_derive_keys(NULL, VEC01_DEVICE_ID, &keys));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_derive_keys(master_seed, VEC01_DEVICE_ID, NULL));
}

/**
 * @brief Test `sl_crypto_hmac_sha256` against Vector 2 MAC, RFC 4231 Test Case 2, and edge cases.
 */
static void test_hmac_sha256_vectors_and_edge_cases(void)
{
    sl_keyset_t keys;
    uint8_t out_mac[SL_KEY_SIZE_32B];
    uint8_t exp_tag_prefix[SL_MAC_TAG_SIZE];
    uint8_t mac_msg[TEST_BLE_HEADER_SIZE + SL_NONCE_SIZE + SL_IV_SIZE + TEST_AES_BLOCK_SIZE];
    uint8_t rfc_key[4];
    uint8_t rfc_msg[28];
    uint8_t rfc_expected[SL_KEY_SIZE_32B];
    uint8_t empty_mac_null[SL_KEY_SIZE_32B];
    uint8_t empty_mac_nonnull[SL_KEY_SIZE_32B];
    const uint8_t dummy_byte = 0x00U;

    derive_vector_01_keys(&keys);

    /* Vector 2 CMD_UNLOCK MAC input: Header(4) || Nonce(16) || IV(16) || CT(16) = 52 bytes */
    (void)hex_to_bytes("01200110"
                       "102030405060708090a0b0c0d0e0f001"
                       "2122232425262728292a2b2c2d2e2f30"
                       "2e9daac5b89d859468fb10c5e8179e80",
                       mac_msg, sizeof(mac_msg));
    (void)hex_to_bytes("3d83406fe3b7ff8ce1d720ee179e2cec", exp_tag_prefix, sizeof(exp_tag_prefix));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_hmac_sha256(keys.k_mac, SL_KEY_SIZE_32B, mac_msg,
                                                           sizeof(mac_msg), out_mac));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(exp_tag_prefix, out_mac, SL_MAC_TAG_SIZE);

    /* RFC 4231 Test Case 2: key = "Jefe", data = "what do ya want for nothing?" */
    (void)memcpy(rfc_key, "Jefe", sizeof(rfc_key));
    (void)memcpy(rfc_msg, "what do ya want for nothing?", sizeof(rfc_msg));
    (void)hex_to_bytes("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
                       rfc_expected, sizeof(rfc_expected));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_hmac_sha256(rfc_key, sizeof(rfc_key), rfc_msg,
                                                           sizeof(rfc_msg), out_mac));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(rfc_expected, out_mac, SL_KEY_SIZE_32B);

    /* Empty message (`msg_len == 0U`) with NULL vs non-NULL msg must match */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_hmac_sha256(keys.k_mac, SL_KEY_SIZE_32B, NULL, 0U,
                                                           empty_mac_null));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_hmac_sha256(keys.k_mac, SL_KEY_SIZE_32B, &dummy_byte,
                                                           0U, empty_mac_nonnull));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(empty_mac_nonnull, empty_mac_null, SL_KEY_SIZE_32B);

    /* Invalid argument checks */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_hmac_sha256(NULL, 32U, mac_msg, 4U, out_mac));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_hmac_sha256(keys.k_mac, 0U, mac_msg, 4U, out_mac));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_hmac_sha256(keys.k_mac, 32U, NULL, 4U, out_mac));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_hmac_sha256(keys.k_mac, 32U, mac_msg, 4U, NULL));
}

/**
 * @brief Test Vector 2: EtM decryption of provisioning and unlock session BLE frames.
 */
static void test_vector_02_etm_decrypt_provision_and_unlock(void)
{
    sl_keyset_t keys;
    derive_vector_01_keys(&keys);

    /* Provisioning: CMD_PROVISION_CONFIRM & RESP_OK */
    assert_etm_vector_decrypt(&keys, "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf", "01020110",
                              "11223344556677889900aabbccddeeff",
                              "32cfd4e17fb56f5148369c9e17313839",
                              "795396d9e776ff1e2520d555b3d3d314", "31304b4f");

    assert_etm_vector_decrypt(&keys, "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf", "01800310",
                              "ffeeddccbbaa00998877665544332211",
                              "ddce55c77d2a384d13092ee62aef6255",
                              "3a4dd91da764b17ed6dc3a11beec02c3", "02003c0f70fc186b");

    /* Unlock session: CMD_UNLOCK & RESP_OK */
    assert_etm_vector_decrypt(&keys, "102030405060708090a0b0c0d0e0f001", "01200110",
                              "2122232425262728292a2b2c2d2e2f30",
                              "2e9daac5b89d859468fb10c5e8179e80",
                              "3d83406fe3b7ff8ce1d720ee179e2cec", "01000000");

    assert_etm_vector_decrypt(&keys, "102030405060708090a0b0c0d0e0f001", "01800310",
                              "3132333435363738393a3b3c3d3e3f40",
                              "5072abb0cddfd3352573733aa07678a7",
                              "8f26a46e82efeed3aa55ffc1c0c2febc", "20010e0f00fe186b");
}

/**
 * @brief Test Vector 3: EtM decryption of `CMD_SYNC_TIME` and rejection of 1-bit CT tamper.
 */
static void test_vector_03_etm_decrypt_sync_time(void)
{
    sl_keyset_t keys;
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t frame[TEST_ETM_FRAME_52B];
    uint8_t out_pt[TEST_MAX_PAYLOAD_LEN];
    size_t out_pt_len = sizeof(out_pt);

    derive_vector_01_keys(&keys);

    assert_etm_vector_decrypt(&keys, "778899aabbccddeeff00112233445566", "01210110",
                              "0f1e2d3c4b5a69788796a5b4c3d2e1f0",
                              "94c79bc0902ac3da0fd3a19665706c6a",
                              "38fed9398d6830ea6cd7fd79bf0de404", "800a196ba401");

    /* Tampered ciphertext (1 bit flipped) from Vector 3 */
    (void)hex_to_bytes("778899aabbccddeeff00112233445566", nonce, sizeof(nonce));
    TEST_ASSERT_EQUAL_UINT32(
        TEST_ETM_FRAME_52B,
        (uint32_t)hex_to_bytes("012101100f1e2d3c4b5a69788796a5b4c3d2e1f0"
                               "90c79bc0902ac3da0fd3a19665706c6a"
                               "38fed9398d6830ea6cd7fd79bf0de404",
                               frame, sizeof(frame)));

    (void)memset(out_pt, (int)TEST_SENTINEL_BYTE, sizeof(out_pt));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_AUTH_FAIL,
        (int32_t)sl_crypto_etm_decrypt(&keys, &frame[0], TEST_BLE_HEADER_SIZE, nonce, &frame[4],
                                       &frame[20], TEST_AES_BLOCK_SIZE, &frame[36], out_pt,
                                       &out_pt_len));
    TEST_ASSERT_EACH_EQUAL_UINT8(TEST_SENTINEL_BYTE, out_pt, (uint32_t)sizeof(out_pt));
}

/**
 * @brief Test Vector 4: EtM decryption of blacklist, change master PIN, unpair, and 1-bit Tag tamper.
 */
static void test_vector_04_etm_decrypt_blacklist_change_unpair(void)
{
    sl_keyset_t keys;
    uint8_t nonce[SL_NONCE_SIZE];
    uint8_t frame[TEST_ETM_FRAME_52B];
    uint8_t out_pt[TEST_MAX_PAYLOAD_LEN];
    size_t out_pt_len = sizeof(out_pt);

    derive_vector_01_keys(&keys);

    assert_etm_vector_decrypt(&keys, "2233445566778899aabbccddeeff0011", "01240110",
                              "90817263544536271809aabbccddeeff",
                              "56c45692600c569a569c2fd162f84607",
                              "2cc97e8403857b6e0a5ff9c7913ffc75", "1706056097dcf8bee09d0700");

    assert_etm_vector_decrypt(&keys, "33445566778899aabbccddeeff001122", "01230110",
                              "0112233445566778899aabbccddeeff0",
                              "ddc404719798695f4997692fe0178de7",
                              "70bb2828acc9f266e4fa298af08bc23b", "06363534333231");

    assert_etm_vector_decrypt(&keys, "deadbeefcafebabe0123456789abcdef", "01300110",
                              "6162636465666768696a6b6c6d6e6f70",
                              "c016ce9ac1b7eaa1af20969ee7ac6471",
                              "68e56a3ed76eba17ba4c9bb9c6addd99", "52504e55");

    /* Tampered tag (1 bit flipped) from Vector 4 */
    (void)hex_to_bytes("2233445566778899aabbccddeeff0011", nonce, sizeof(nonce));
    TEST_ASSERT_EQUAL_UINT32(
        TEST_ETM_FRAME_52B,
        (uint32_t)hex_to_bytes("0124011090817263544536271809aabbccddeeff"
                               "56c45692600c569a569c2fd162f84607"
                               "2cc97e8403857b6e0a5ff9c7913fec75",
                               frame, sizeof(frame)));

    (void)memset(out_pt, (int)TEST_SENTINEL_BYTE, sizeof(out_pt));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_AUTH_FAIL,
        (int32_t)sl_crypto_etm_decrypt(&keys, &frame[0], TEST_BLE_HEADER_SIZE, nonce, &frame[4],
                                       &frame[20], TEST_AES_BLOCK_SIZE, &frame[36], out_pt,
                                       &out_pt_len));
    TEST_ASSERT_EACH_EQUAL_UINT8(TEST_SENTINEL_BYTE, out_pt, (uint32_t)sizeof(out_pt));
}

/**
 * @brief Test Vector 5: Multi-block AES-128-CBC EtM decryption (`RESP_LOGS_PAGE`, 128B CT -> 126B PT).
 */
static void test_vector_05_etm_decrypt_multiblock_logs_page(void)
{
    sl_keyset_t keys;
    derive_vector_01_keys(&keys);

    assert_etm_vector_decrypt(&keys, "5566778899aabbccddeeff0011223344", "01220110",
                              "4142434445464748494a4b4c4d4e4f50",
                              "3370cda0424833ad0dc5644008c2a0ee",
                              "dfd927c2e8a48d1bbf9eab5b2917bc85", "000006");

    assert_etm_vector_decrypt(
        &keys, "5566778899aabbccddeeff0011223344", "01a20780", "5152535455565758595a5b5c5d5e5f60",
        "f44dff3a0518d77b3eb7234f14c374ecdffcf2233d400fbf22ce6aaf5f47e682"
        "4ad839e8ced4e9a054927aa20228951f85368f63243f9d23fe5e949ee6bff7e4"
        "701a5cb1d837c8bc93d645cc71b1baeab7a057d03142c66a0e2a34c6cddc20d7"
        "af2bd0a2f6a952c8c31cbdc30fd76062270f6df7119344be7b52fb64066a71e2",
        "67985376cf5c54b5128d882284eff92b",
        "0c00000006000100acfc186b01000e0f00004f0b562a3ab685ab0200e8fc186b"
        "02001706056038b0ecc405076a77030024fd186b040300000000079b669bfad9"
        "7040040060fd186b06020000000097dad8d64d151a7705009cfd186b07001706"
        "0560f5f5df40e1bc44290600d8fd186b0300000000001eb81037476dd042");
}

/**
 * @brief Test Vector 2 negative fixtures: 1-bit tampers & replay must fail without leaking plaintext.
 */
static void test_etm_tamper_1bit_rejects_without_plaintext_leak(void)
{
    static const char *const tamper_frames_hex[4] = {
        /* 0: tampered_ciphertext_1bit_hex */
        "012001102122232425262728292a2b2c2d2e2f302e9daac5b89c859468fb10c5e8179e80"
        "3d83406fe3b7ff8ce1d720ee179e2cec",
        /* 1: tampered_tag_1bit_hex */
        "012001102122232425262728292a2b2c2d2e2f302e9daac5b89d859468fb10c5e8179e80"
        "3d83406fe3b7ff8ce1d720ee179e2ced",
        /* 2: tampered_iv_1bit_hex */
        "01200110a122232425262728292a2b2c2d2e2f302e9daac5b89d859468fb10c5e8179e80"
        "3d83406fe3b7ff8ce1d720ee179e2cec",
        /* 3: reflected_header_flag_hex */
        "012003102122232425262728292a2b2c2d2e2f302e9daac5b89d859468fb10c5e8179e80"
        "3d83406fe3b7ff8ce1d720ee179e2cec"};
    sl_keyset_t keys;
    uint8_t unlock_nonce[SL_NONCE_SIZE];
    uint8_t wrong_nonce[SL_NONCE_SIZE];
    uint8_t frame[TEST_ETM_FRAME_52B];
    uint8_t valid_frame[TEST_ETM_FRAME_52B];
    uint8_t out_pt[TEST_MAX_PAYLOAD_LEN];
    size_t out_pt_len = sizeof(out_pt);

    derive_vector_01_keys(&keys);
    (void)hex_to_bytes("102030405060708090a0b0c0d0e0f001", unlock_nonce, sizeof(unlock_nonce));
    (void)hex_to_bytes("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf", wrong_nonce, sizeof(wrong_nonce));

    for (size_t i = 0U; i < 4U; ++i)
    {
        TEST_ASSERT_EQUAL_UINT32(
            TEST_ETM_FRAME_52B, (uint32_t)hex_to_bytes(tamper_frames_hex[i], frame, sizeof(frame)));
        (void)memset(out_pt, (int)TEST_SENTINEL_BYTE, sizeof(out_pt));
        out_pt_len = sizeof(out_pt);

        TEST_ASSERT_EQUAL_INT32(
            (int32_t)SL_ERR_AUTH_FAIL,
            (int32_t)sl_crypto_etm_decrypt(&keys, &frame[0], TEST_BLE_HEADER_SIZE, unlock_nonce,
                                           &frame[4], &frame[20], TEST_AES_BLOCK_SIZE, &frame[36],
                                           out_pt, &out_pt_len));
        /* Output buffer must remain completely untouched because MAC fails before AES decrypt */
        TEST_ASSERT_EACH_EQUAL_UINT8(TEST_SENTINEL_BYTE, out_pt, (uint32_t)sizeof(out_pt));
    }

    /* Replay attempt: valid CMD_UNLOCK frame verified against wrong session Nonce */
    TEST_ASSERT_EQUAL_UINT32(
        TEST_ETM_FRAME_52B,
        (uint32_t)hex_to_bytes("012001102122232425262728292a2b2c2d2e2f30"
                               "2e9daac5b89d859468fb10c5e8179e80"
                               "3d83406fe3b7ff8ce1d720ee179e2cec",
                               valid_frame, sizeof(valid_frame)));
    (void)memset(out_pt, (int)TEST_SENTINEL_BYTE, sizeof(out_pt));
    out_pt_len = sizeof(out_pt);
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_AUTH_FAIL,
        (int32_t)sl_crypto_etm_decrypt(&keys, &valid_frame[0], TEST_BLE_HEADER_SIZE, wrong_nonce,
                                       &valid_frame[4], &valid_frame[20], TEST_AES_BLOCK_SIZE,
                                       &valid_frame[36], out_pt, &out_pt_len));
    TEST_ASSERT_EACH_EQUAL_UINT8(TEST_SENTINEL_BYTE, out_pt, (uint32_t)sizeof(out_pt));
}

/**
 * @brief Verify that invalid PKCS#7 padding under a valid HMAC tag fails and wipes partial plaintext.
 */
static void test_etm_invalid_pkcs7_padding_rejected_and_wiped(void)
{
    static const uint8_t header[TEST_BLE_HEADER_SIZE] = {0x01U, 0x20U, 0x01U, 0x10U};
    static const uint8_t nonce[SL_NONCE_SIZE] = {
        0x10U, 0x20U, 0x30U, 0x40U, 0x50U, 0x60U, 0x70U, 0x80U,
        0x90U, 0xA0U, 0xB0U, 0xC0U, 0xD0U, 0xE0U, 0xF0U, 0x01U};
    static const uint8_t iv[SL_IV_SIZE] = {
        0x01U, 0x02U, 0x03U, 0x04U, 0x05U, 0x06U, 0x07U, 0x08U,
        0x09U, 0x0AU, 0x0BU, 0x0CU, 0x0DU, 0x0EU, 0x0FU, 0x10U};
    sl_keyset_t keys;
    uint8_t raw_padded[2U * TEST_AES_BLOCK_SIZE];
    uint8_t ct[2U * TEST_AES_BLOCK_SIZE];
    uint8_t tag[SL_MAC_TAG_SIZE];
    uint8_t out_pt[2U * TEST_AES_BLOCK_SIZE];
    size_t out_pt_len = 0U;

    derive_vector_01_keys(&keys);

    /* Case A: 1-block ciphertext with pad_val == 0x00 */
    (void)memset(raw_padded, 0x41, TEST_AES_BLOCK_SIZE);
    raw_padded[TEST_AES_BLOCK_SIZE - 1U] = 0x00U;
    craft_etm_frame_raw_padded(&keys, header, nonce, iv, raw_padded, TEST_AES_BLOCK_SIZE, ct, tag);
    out_pt_len = sizeof(out_pt);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce, iv,
                                                           ct, TEST_AES_BLOCK_SIZE, tag, out_pt,
                                                           &out_pt_len));
    TEST_ASSERT_EQUAL_UINT32(0U, (uint32_t)out_pt_len);

    /* Case B: 1-block ciphertext with pad_val == 0x11 (> 16) */
    (void)memset(raw_padded, 0x42, TEST_AES_BLOCK_SIZE);
    raw_padded[TEST_AES_BLOCK_SIZE - 1U] = 0x11U;
    craft_etm_frame_raw_padded(&keys, header, nonce, iv, raw_padded, TEST_AES_BLOCK_SIZE, ct, tag);
    out_pt_len = sizeof(out_pt);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce, iv,
                                                           ct, TEST_AES_BLOCK_SIZE, tag, out_pt,
                                                           &out_pt_len));
    TEST_ASSERT_EQUAL_UINT32(0U, (uint32_t)out_pt_len);

    /* Case C: 2-block ciphertext with mismatched final padding byte (`0x03` followed by `0x04`) */
    (void)memset(raw_padded, 0x5AU, TEST_AES_BLOCK_SIZE);
    (void)memset(&raw_padded[TEST_AES_BLOCK_SIZE], 0x5BU, TEST_AES_BLOCK_SIZE);
    raw_padded[(2U * TEST_AES_BLOCK_SIZE) - 4U] = 0x04U;
    raw_padded[(2U * TEST_AES_BLOCK_SIZE) - 3U] = 0x04U;
    raw_padded[(2U * TEST_AES_BLOCK_SIZE) - 2U] = 0x03U;
    raw_padded[(2U * TEST_AES_BLOCK_SIZE) - 1U] = 0x04U;
    craft_etm_frame_raw_padded(&keys, header, nonce, iv, raw_padded, sizeof(raw_padded), ct, tag);

    (void)memset(out_pt, (int)TEST_SENTINEL_BYTE, sizeof(out_pt));
    out_pt_len = sizeof(out_pt);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_AUTH_FAIL,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce, iv,
                                                           ct, sizeof(raw_padded), tag, out_pt,
                                                           &out_pt_len));
    TEST_ASSERT_EQUAL_UINT32(0U, (uint32_t)out_pt_len);
    /* First block written during CBC pass must be wiped on final-block failure */
    TEST_ASSERT_EACH_EQUAL_UINT8(0x00U, out_pt, TEST_AES_BLOCK_SIZE);
}

/**
 * @brief Test EtM encrypt->decrypt roundtrips across block boundaries, IV randomness, and arg errors.
 */
static void test_etm_encrypt_decrypt_roundtrip_and_boundaries(void)
{
    static const size_t lengths[8] = {0U, 1U, 4U, 15U, 16U, 17U, 32U, 126U};
    static const uint8_t header[TEST_BLE_HEADER_SIZE] = {0x01U, 0x80U, 0x03U, 0x10U};
    static const uint8_t nonce[SL_NONCE_SIZE] = {
        0xAAU, 0xBBU, 0xCCU, 0xDDU, 0xEEU, 0xFFU, 0x00U, 0x11U,
        0x22U, 0x33U, 0x44U, 0x55U, 0x66U, 0x77U, 0x88U, 0x99U};
    sl_keyset_t keys;
    uint8_t pt_in[TEST_MAX_PAYLOAD_LEN];
    uint8_t ct[TEST_MAX_PAYLOAD_LEN];
    uint8_t pt_out[TEST_MAX_PAYLOAD_LEN];
    uint8_t iv1[SL_IV_SIZE];
    uint8_t iv2[SL_IV_SIZE];
    uint8_t tag[SL_MAC_TAG_SIZE];
    size_t ct_len = 0U;
    size_t pt_out_len = 0U;

    derive_vector_01_keys(&keys);
    for (size_t idx = 0U; idx < sizeof(pt_in); ++idx)
    {
        pt_in[idx] = (uint8_t)((idx * 13U) ^ 0x5AU);
    }

    for (size_t i = 0U; i < 8U; ++i)
    {
        const size_t pt_len = lengths[i];
        const size_t expected_ct_len =
            pt_len + (TEST_AES_BLOCK_SIZE - (pt_len % TEST_AES_BLOCK_SIZE));
        const uint8_t *pt_ptr = (pt_len == 0U) ? NULL : pt_in;

        ct_len = sizeof(ct);
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                               pt_ptr, pt_len, iv1, ct, &ct_len,
                                                               tag));
        TEST_ASSERT_EQUAL_UINT32((uint32_t)expected_ct_len, (uint32_t)ct_len);

        pt_out_len = sizeof(pt_out);
        (void)memset(pt_out, (int)TEST_SENTINEL_BYTE, sizeof(pt_out));
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce,
                                                               iv1, ct, ct_len, tag, pt_out,
                                                               &pt_out_len));
        TEST_ASSERT_EQUAL_UINT32((uint32_t)pt_len, (uint32_t)pt_out_len);
        if (pt_len > 0U)
        {
            TEST_ASSERT_EQUAL_UINT8_ARRAY(pt_in, pt_out, (uint32_t)pt_len);
        }

        /* Buffer-too-small checks on encrypt and decrypt */
        ct_len = expected_ct_len - 1U;
        TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_BUFFER_TOO_SMALL,
                                (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                               pt_ptr, pt_len, iv2, ct, &ct_len,
                                                               tag));

        if (pt_len > 0U)
        {
            ct_len = sizeof(ct);
            TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                                    (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header),
                                                                   nonce, pt_ptr, pt_len, iv2, ct,
                                                                   &ct_len, tag));
            pt_out_len = pt_len - 1U;
            (void)memset(pt_out, (int)TEST_SENTINEL_BYTE, sizeof(pt_out));
            TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_BUFFER_TOO_SMALL,
                                    (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header),
                                                                   nonce, iv2, ct, ct_len, tag,
                                                                   pt_out, &pt_out_len));
            TEST_ASSERT_EQUAL_UINT32(0U, (uint32_t)pt_out_len);
        }
    }

    /* Fresh random IV verification across two consecutive encrypt calls with identical inputs */
    ct_len = sizeof(ct);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                           pt_in, 8U, iv1, ct, &ct_len, tag));
    ct_len = sizeof(ct);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                           pt_in, 8U, iv2, ct, &ct_len, tag));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(iv1, iv2, SL_IV_SIZE));

    /* Decrypt buffer-too-small before final block (2-block CT with 15-byte output capacity) */
    ct_len = sizeof(ct);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                           pt_in, 20U, iv1, ct, &ct_len, tag));
    pt_out_len = 15U;
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_BUFFER_TOO_SMALL,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce,
                                                           iv1, ct, ct_len, tag, pt_out,
                                                           &pt_out_len));
    TEST_ASSERT_EQUAL_UINT32(0U, (uint32_t)pt_out_len);

    /* NULL / invalid length checks on encrypt and decrypt */
    ct_len = sizeof(ct);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_encrypt(NULL, header, sizeof(header), nonce,
                                                           pt_in, 4U, iv1, ct, &ct_len, tag));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_encrypt(&keys, header, 0U, nonce, pt_in, 4U,
                                                           iv1, ct, &ct_len, tag));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                           NULL, 4U, iv1, ct, &ct_len, tag));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_encrypt(&keys, header, sizeof(header), nonce,
                                                           pt_in, SIZE_MAX, iv1, ct, &ct_len,
                                                           tag));

    pt_out_len = sizeof(pt_out);
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_decrypt(NULL, header, sizeof(header), nonce,
                                                           iv1, ct, TEST_AES_BLOCK_SIZE, tag,
                                                           pt_out, &pt_out_len));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce,
                                                           iv1, ct, 0U, tag, pt_out, &pt_out_len));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce,
                                                           iv1, ct, 15U, tag, pt_out,
                                                           &pt_out_len));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_etm_decrypt(&keys, header, sizeof(header), nonce,
                                                           iv1, ct, 17U, tag, pt_out,
                                                           &pt_out_len));
}

/**
 * @brief Test Vector 11: PBKDF2-HMAC-SHA256 Master PIN verification and argument checks.
 */
static void test_vector_11_pbkdf2_master_pin(void)
{
    static const uint8_t pin_ok[6] = {'1', '2', '3', '4', '5', '6'};
    static const uint8_t pin_wrong[6] = {'6', '5', '4', '3', '2', '1'};
    uint8_t salt[SL_PBKDF2_SALT_SIZE];
    uint8_t expected_hash[SL_PBKDF2_HASH_SIZE];
    uint8_t actual_hash[SL_PBKDF2_HASH_SIZE];

    TEST_ASSERT_EQUAL_UINT32(
        SL_PBKDF2_SALT_SIZE,
        (uint32_t)hex_to_bytes("9f8e7d6c5b4a39281706f5e4d3c2b1a0", salt, sizeof(salt)));
    TEST_ASSERT_EQUAL_UINT32(
        SL_PBKDF2_HASH_SIZE,
        (uint32_t)hex_to_bytes("7b6fda4de5dbbe43b9edf06e0ca7be5e"
                               "3347bee0e232c16afce8f647f38efde1",
                               expected_hash, sizeof(expected_hash)));

    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_pbkdf2_sha256(pin_ok, sizeof(pin_ok), salt, SL_PBKDF2_ITERATIONS,
                                         actual_hash));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expected_hash, actual_hash, SL_PBKDF2_HASH_SIZE);
    TEST_ASSERT_TRUE(sl_crypto_ct_equal(expected_hash, actual_hash, SL_PBKDF2_HASH_SIZE));

    /* Wrong PIN must produce a distinct hash */
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_OK,
        (int32_t)sl_crypto_pbkdf2_sha256(pin_wrong, sizeof(pin_wrong), salt, SL_PBKDF2_ITERATIONS,
                                         actual_hash));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(expected_hash, actual_hash, SL_PBKDF2_HASH_SIZE));

    /* Invalid argument checks */
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_crypto_pbkdf2_sha256(NULL, 6U, salt, SL_PBKDF2_ITERATIONS, actual_hash));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_crypto_pbkdf2_sha256(pin_ok, 0U, salt, SL_PBKDF2_ITERATIONS, actual_hash));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_crypto_pbkdf2_sha256(pin_ok, 6U, NULL, SL_PBKDF2_ITERATIONS, actual_hash));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_pbkdf2_sha256(pin_ok, 6U, salt, 0U, actual_hash));
    TEST_ASSERT_EQUAL_INT32(
        (int32_t)SL_ERR_INVALID_ARG,
        (int32_t)sl_crypto_pbkdf2_sha256(pin_ok, 6U, salt, SL_PBKDF2_ITERATIONS, NULL));
}

/**
 * @brief Test `sl_crypto_random_bytes` entropy generation and `sl_crypto_ct_equal` boundaries.
 */
static void test_random_bytes_and_ct_equal(void)
{
    uint8_t rand_a[32];
    uint8_t rand_b[32];
    uint8_t buf_a[16];
    uint8_t buf_b[16];

    (void)memset(rand_a, 0, sizeof(rand_a));
    (void)memset(rand_b, 0, sizeof(rand_b));

    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_random_bytes(rand_a, sizeof(rand_a)));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_OK,
                            (int32_t)sl_crypto_random_bytes(rand_b, sizeof(rand_b)));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(rand_a, rand_b, sizeof(rand_a)));

    /* Reject NULL or zero length */
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_random_bytes(NULL, sizeof(rand_a)));
    TEST_ASSERT_EQUAL_INT32((int32_t)SL_ERR_INVALID_ARG,
                            (int32_t)sl_crypto_random_bytes(rand_a, 0U));

    /* Constant-time byte array comparison checks */
    for (size_t i = 0U; i < sizeof(buf_a); ++i)
    {
        buf_a[i] = (uint8_t)(i + 1U);
        buf_b[i] = (uint8_t)(i + 1U);
    }
    TEST_ASSERT_TRUE(sl_crypto_ct_equal(buf_a, buf_b, sizeof(buf_a)));

    /* 1-bit difference at first byte, middle byte, and last byte */
    buf_b[0] ^= 0x01U;
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(buf_a, buf_b, sizeof(buf_a)));
    buf_b[0] = buf_a[0];

    buf_b[7] ^= 0x80U;
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(buf_a, buf_b, sizeof(buf_a)));
    buf_b[7] = buf_a[7];

    buf_b[sizeof(buf_b) - 1U] ^= 0x01U;
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(buf_a, buf_b, sizeof(buf_a)));
    buf_b[sizeof(buf_b) - 1U] = buf_a[sizeof(buf_b) - 1U];

    /* NULL / zero-length comparison must return false */
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(NULL, buf_b, sizeof(buf_a)));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(buf_a, NULL, sizeof(buf_a)));
    TEST_ASSERT_FALSE(sl_crypto_ct_equal(buf_a, buf_b, 0U));
}

/**
 * @brief Host unit test runner entry point for `test_sl_crypto`.
 *
 * @return Zero if all Unity tests pass, non-zero otherwise.
 */
int main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_vector_01_hkdf_derive_keys);
    RUN_TEST(test_hmac_sha256_vectors_and_edge_cases);
    RUN_TEST(test_vector_02_etm_decrypt_provision_and_unlock);
    RUN_TEST(test_vector_03_etm_decrypt_sync_time);
    RUN_TEST(test_vector_04_etm_decrypt_blacklist_change_unpair);
    RUN_TEST(test_vector_05_etm_decrypt_multiblock_logs_page);
    RUN_TEST(test_etm_tamper_1bit_rejects_without_plaintext_leak);
    RUN_TEST(test_etm_invalid_pkcs7_padding_rejected_and_wiped);
    RUN_TEST(test_etm_encrypt_decrypt_roundtrip_and_boundaries);
    RUN_TEST(test_vector_11_pbkdf2_master_pin);
    RUN_TEST(test_random_bytes_and_ct_equal);
    return UNITY_END();
}
