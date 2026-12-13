/**
 * @file sl_crypto.h
 * @brief Hardware-accelerated cryptographic primitives for SmartLock (`mbedTLS` wrapper).
 *
 * @note Provides HKDF-SHA256 key separation, CSPRNG/HW TRNG bytes, HMAC-SHA256,
 *       Encrypt-then-MAC (AES-128-CBC PKCS#7 + HMAC-SHA256), PBKDF2-HMAC-SHA256,
 *       and constant-time comparison. Sensitive stack buffers are zeroized on exit.
 */

#ifndef SL_CRYPTO_H
#define SL_CRYPTO_H

#include "sl_types.h"

/**
 * @brief Derive the 3 domain-separated keys (K_ENC, K_MAC, K_PIN) from Master_Seed.
 *
 * Internally executes RFC 5869 HKDF-SHA256 with Big-Endian salt `uint32_BE(device_id)`
 * and frozen internal `info` labels:
 *   - `k_enc` (16B): `"BLE_ENC_V1"` (10 bytes, without NUL terminator)
 *   - `k_mac` (32B): `"BLE_MAC_V1"` (10 bytes, without NUL terminator)
 *   - `k_pin` (32B): `"PIN_FEISTEL_V1"` (14 bytes, without NUL terminator)
 *
 * @param[in]  master_seed  32-byte root secret generated via HW TRNG during provisioning.
 * @param[in]  device_id    32-bit lock identifier (serialized Big-Endian as HKDF salt).
 * @param[out] out_keys     Caller-allocated `sl_keyset_t` receiving derived keys.
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` if pointers are NULL;
 *         `SL_ERR_CRYPTO_FAIL` on mbedTLS HKDF error.
 */
sl_status_t sl_crypto_derive_keys(const uint8_t master_seed[SL_KEY_SIZE_32B],
                                  uint32_t device_id,
                                  sl_keyset_t *out_keys);

/**
 * @brief Generate cryptographically secure random bytes.
 *
 * Uses `esp_fill_random()` on ESP32 hardware and `getrandom()` (or `/dev/urandom`) on host.
 *
 * @param[out] out_buf  Destination buffer to fill with random bytes (non-NULL).
 * @param[in]  len      Number of random bytes to generate (must be > 0).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` if `out_buf` is NULL or `len == 0`;
 *         `SL_ERR_CRYPTO_FAIL` if OS entropy source fails.
 */
sl_status_t sl_crypto_random_bytes(uint8_t *out_buf, size_t len);

/**
 * @brief Compute a full 32-byte HMAC-SHA256 digest.
 *
 * @param[in]  key      Pointer to HMAC key bytes (non-NULL, `key_len > 0`).
 * @param[in]  key_len  Length of `key` in bytes.
 * @param[in]  msg      Pointer to message buffer (may be NULL only if `msg_len == 0`).
 * @param[in]  msg_len  Length of `msg` in bytes.
 * @param[out] out_mac  32-byte output buffer receiving the HMAC-SHA256 digest.
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` on invalid arguments;
 *         `SL_ERR_CRYPTO_FAIL` on mbedTLS HMAC failure.
 */
sl_status_t sl_crypto_hmac_sha256(const uint8_t *key,
                                  size_t key_len,
                                  const uint8_t *msg,
                                  size_t msg_len,
                                  uint8_t out_mac[SL_KEY_SIZE_32B]);

/**
 * @brief Encrypt and authenticate a BLE payload using Encrypt-then-MAC (EtM).
 *
 * Pads `plaintext` using PKCS#7, encrypts with AES-128-CBC (`keys->k_enc`), generates a
 * fresh random 16-byte IV, and computes:
 * `out_tag = HMAC-SHA256(keys->k_mac, header || nonce || out_iv || out_ct)[0..15]`.
 *
 * @param[in]     keys        Active `sl_keyset_t` containing `k_enc` and `k_mac`.
 * @param[in]     header      4-byte BLE frame header (already includes `PayloadLen` of ciphertext).
 * @param[in]     header_len  Length of `header` in bytes (must be 4).
 * @param[in]     nonce       16-byte single-use session challenge Nonce.
 * @param[in]     plaintext   Input plaintext payload buffer (may be NULL only if `pt_len == 0`).
 * @param[in]     pt_len      Length of `plaintext` in bytes.
 * @param[out]    out_iv      16-byte output buffer receiving the randomly generated CBC IV.
 * @param[out]    out_ct      Output ciphertext buffer (size >= padded length, multiple of 16).
 * @param[in,out] out_ct_len  On entry: capacity of `out_ct` in bytes. On exit: written ciphertext bytes.
 * @param[out]    out_tag     16-byte output buffer receiving the truncated HMAC-SHA256 tag.
 *
 * @return `SL_OK` on success; `SL_ERR_BUFFER_TOO_SMALL` if `*out_ct_len` is insufficient;
 *         `SL_ERR_INVALID_ARG` or `SL_ERR_CRYPTO_FAIL` on invalid input or crypto error.
 */
sl_status_t sl_crypto_etm_encrypt(const sl_keyset_t *keys,
                                  const uint8_t *header,
                                  size_t header_len,
                                  const uint8_t nonce[SL_NONCE_SIZE],
                                  const uint8_t *plaintext,
                                  size_t pt_len,
                                  uint8_t out_iv[SL_IV_SIZE],
                                  uint8_t *out_ct,
                                  size_t *out_ct_len,
                                  uint8_t out_tag[SL_MAC_TAG_SIZE]);

/**
 * @brief Verify HMAC-SHA256 tag in constant time before decrypting BLE ciphertext.
 *
 * Always authenticates `header || nonce || iv || ct` with `sl_crypto_ct_equal()` BEFORE
 * invoking AES-128-CBC decryption or PKCS#7 unpadding (fail-closed, padding-oracle safe).
 *
 * @param[in]     keys        Active `sl_keyset_t` containing `k_enc` and `k_mac`.
 * @param[in]     header      4-byte BLE frame header.
 * @param[in]     header_len  Length of `header` in bytes (must be 4).
 * @param[in]     nonce       16-byte expected session Nonce.
 * @param[in]     iv          16-byte AES-CBC initialization vector from frame.
 * @param[in]     ct          Ciphertext buffer (`ct_len >= 16` and multiple of 16).
 * @param[in]     ct_len      Length of `ct` in bytes.
 * @param[in]     tag         16-byte authentication tag received in frame.
 * @param[out]    out_pt      Output buffer receiving unpadded plaintext.
 * @param[in,out] out_pt_len  On entry: capacity of `out_pt` in bytes. On exit: unpadded plaintext length.
 *
 * @return `SL_OK` on success; `SL_ERR_AUTH_FAIL` on Tag mismatch or invalid PKCS#7 padding;
 *         `SL_ERR_BUFFER_TOO_SMALL`, `SL_ERR_INVALID_ARG`, or `SL_ERR_CRYPTO_FAIL` otherwise.
 */
sl_status_t sl_crypto_etm_decrypt(const sl_keyset_t *keys,
                                  const uint8_t *header,
                                  size_t header_len,
                                  const uint8_t nonce[SL_NONCE_SIZE],
                                  const uint8_t iv[SL_IV_SIZE],
                                  const uint8_t *ct,
                                  size_t ct_len,
                                  const uint8_t tag[SL_MAC_TAG_SIZE],
                                  uint8_t *out_pt,
                                  size_t *out_pt_len);

/**
 * @brief Derive a 32-byte key from a password/PIN using PBKDF2-HMAC-SHA256.
 *
 * @param[in]  password    Password/PIN byte buffer (e.g., 6 ASCII digits for Master PIN).
 * @param[in]  pass_len    Length of `password` in bytes (`> 0`).
 * @param[in]  salt        16-byte random salt.
 * @param[in]  iterations  Iteration count (frozen at `SL_PBKDF2_ITERATIONS` = 10,000).
 * @param[out] out_key     32-byte output buffer receiving the derived hash.
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_CRYPTO_FAIL` on failure.
 */
sl_status_t sl_crypto_pbkdf2_sha256(const uint8_t *password,
                                    size_t pass_len,
                                    const uint8_t salt[SL_PBKDF2_SALT_SIZE],
                                    uint32_t iterations,
                                    uint8_t out_key[SL_PBKDF2_HASH_SIZE]);

/**
 * @brief Compare two byte arrays in constant time (timing side-channel resistant).
 *
 * @param[in] a    First byte array (non-NULL if `len > 0`).
 * @param[in] b    Second byte array (non-NULL if `len > 0`).
 * @param[in] len  Number of bytes to compare.
 *
 * @return `true` if all `len` bytes match (and `a != NULL`, `b != NULL`, `len > 0`);
 *         `false` otherwise.
 */
bool sl_crypto_ct_equal(const uint8_t *a, const uint8_t *b, size_t len);

#endif /* SL_CRYPTO_H */
