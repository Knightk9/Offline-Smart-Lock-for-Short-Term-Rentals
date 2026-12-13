#include "../include/sl_crypto.h"
#ifdef ESP_PLATFORM
#include "esp_random.h"
#else
/* cppcheck-suppress misra-c2012-21.6 ; host-only /dev/urandom entropy fallback */
#include <stdio.h>
#endif
#include "mbedtls/aes.h"
#include "mbedtls/hkdf.h"
#include "mbedtls/md.h"
#include "mbedtls/pkcs5.h"
#include "mbedtls/platform_util.h"
#include <string.h>

#define SL_AES_BLOCK_SIZE 16U

/**
 * @brief Return the packed semantic version of the `sl_sec` component.
 *
 * @return Packed 32-bit version encoded as (MAJOR << 16) | (MINOR << 8) | PATCH.
 */
/* cppcheck-suppress misra-c2012-8.7 ; public component API called by main.c */
uint32_t sl_sec_get_version(void) {
  return (((uint32_t)SL_SEC_VERSION_MAJOR << 16U) |
          ((uint32_t)SL_SEC_VERSION_MINOR << 8U) |
          (uint32_t)SL_SEC_VERSION_PATCH);
}

/* Derive K_ENC (16B), K_MAC (32B), K_PIN (32B) from Master_Seed (32B) via
 * HKDF-SHA256 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_crypto API called by external modules and tests */
sl_status_t sl_crypto_derive_keys(const uint8_t master_seed[SL_KEY_SIZE_32B],
                                  uint32_t device_id, sl_keyset_t *out_keys) {
  /* Info strings for HKDF expansion (block-scoped per MISRA-C:2012 Rule 8.9) */
  static const uint8_t k_enc_info[10] = {'B', 'L', 'E', '_', 'E',
                                         'N', 'C', '_', 'V', '1'};
  static const uint8_t k_mac_info[10] = {'B', 'L', 'E', '_', 'M',
                                         'A', 'C', '_', 'V', '1'};
  static const uint8_t k_pin_info[14] = {'P', 'I', 'N', '_', 'F', 'E', 'I',
                                         'S', 'T', 'E', 'L', '_', 'V', '1'};
  sl_status_t status = SL_OK;

  if ((master_seed == NULL) || (out_keys == NULL)) {
    status = SL_ERR_INVALID_ARG;
  } else {
    /* ESP32 is Little-Endian; HKDF salt is uint32 Big-Endian */
    const uint8_t salt_arr[4] = {
        (uint8_t)((device_id >> 24U) & 0xFFU),
        (uint8_t)((device_id >> 16U) & 0xFFU),
        (uint8_t)((device_id >> 8U) & 0xFFU),
        (uint8_t)(device_id & 0xFFU)};
    const mbedtls_md_info_t *md = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    uint8_t prk[SL_KEY_SIZE_32B];

    (void)memset(prk, 0, sizeof(prk));
    if (md == NULL) {
      status = SL_ERR_CRYPTO_FAIL;
    } else {
      if (mbedtls_hkdf_extract(md, salt_arr, 4U, master_seed, SL_KEY_SIZE_32B,
                               prk) != 0) {
        status = SL_ERR_CRYPTO_FAIL;
      }
      if ((status == SL_OK) &&
          (mbedtls_hkdf_expand(md, prk, SL_KEY_SIZE_32B, k_enc_info, 10U,
                               out_keys->k_enc, SL_KEY_SIZE_16B) != 0)) {
        status = SL_ERR_CRYPTO_FAIL;
      }
      if ((status == SL_OK) &&
          (mbedtls_hkdf_expand(md, prk, SL_KEY_SIZE_32B, k_mac_info, 10U,
                               out_keys->k_mac, SL_KEY_SIZE_32B) != 0)) {
        status = SL_ERR_CRYPTO_FAIL;
      }
      if ((status == SL_OK) &&
          (mbedtls_hkdf_expand(md, prk, SL_KEY_SIZE_32B, k_pin_info, 14U,
                               out_keys->k_pin, SL_KEY_SIZE_32B) != 0)) {
        status = SL_ERR_CRYPTO_FAIL;
      }
    }

    /* Remove sensitive intermediate PRK from RAM regardless of outcome */
    mbedtls_platform_zeroize(prk, sizeof(prk));
  }

  return status;
}

/* Generate cryptographically secure random bytes (ESP32 HW TRNG / host CSPRNG)
 */
/* cppcheck-suppress staticFunction ; public sl_crypto API */
sl_status_t sl_crypto_random_bytes(uint8_t *out_buf, size_t len) {
  sl_status_t status = SL_OK;

  if ((out_buf == NULL) || (len == 0U)) {
    status = SL_ERR_INVALID_ARG;
  } else {
#ifdef ESP_PLATFORM
    esp_fill_random(out_buf, len);
#else
    FILE *fp = fopen("/dev/urandom", "rb");
    if (fp == NULL) {
      status = SL_ERR_CRYPTO_FAIL;
    } else {
      const size_t nread = fread(out_buf, 1U, len, fp);
      if (fclose(fp) != 0) {
        status = SL_ERR_CRYPTO_FAIL;
      }
      if (nread != len) {
        status = SL_ERR_CRYPTO_FAIL;
      }
    }
    if (status != SL_OK) {
      mbedtls_platform_zeroize(out_buf, len);
    }
#endif
  }

  return status;
}

/* Compute standard HMAC-SHA256 (32-byte output) */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_crypto API called by external modules and tests */
sl_status_t sl_crypto_hmac_sha256(const uint8_t *key, size_t key_len,
                                  const uint8_t *msg, size_t msg_len,
                                  uint8_t out_mac[SL_KEY_SIZE_32B]) {
  sl_status_t status = SL_OK;

  if ((key == NULL) || (key_len == 0U) || (out_mac == NULL)) {
    status = SL_ERR_INVALID_ARG;
  } else if ((msg == NULL) && (msg_len > 0U)) {
    status = SL_ERR_INVALID_ARG;
  } else {
    const mbedtls_md_info_t *md = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    if (md == NULL) {
      status = SL_ERR_CRYPTO_FAIL;
    } else {
      static const uint8_t empty_msg = 0U;
      const uint8_t *msg_ptr = (msg != NULL) ? msg : &empty_msg;
      const int32_t ret =
          mbedtls_md_hmac(md, key, key_len, msg_ptr, msg_len, out_mac);
      if (ret != 0) {
        status = SL_ERR_CRYPTO_FAIL;
      }
    }
  }

  return status;
}

/* Compute 16-byte truncated HMAC-SHA256 tag over Header || Nonce || IV ||
 * Ciphertext */
static sl_status_t sl_crypto_compute_etm_tag(const uint8_t key[SL_KEY_SIZE_32B],
                                             const uint8_t *header,
                                             size_t header_len,
                                             const uint8_t nonce[SL_NONCE_SIZE],
                                             const uint8_t iv[SL_IV_SIZE],
                                             const uint8_t *ct, size_t ct_len,
                                             uint8_t out_tag[SL_MAC_TAG_SIZE]) {
  sl_status_t status = SL_ERR_CRYPTO_FAIL;
  const mbedtls_md_info_t *md = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
  mbedtls_md_context_t md_ctx;
  uint8_t full_mac[SL_KEY_SIZE_32B];
  bool ctx_initialized = false;

  if (md != NULL) {
    mbedtls_md_init(&md_ctx);
    ctx_initialized = true;

    if (mbedtls_md_setup(&md_ctx, md, 1) == 0) {
      int32_t rc = mbedtls_md_hmac_starts(&md_ctx, key, SL_KEY_SIZE_32B);
      if (rc == 0) {
        rc = mbedtls_md_hmac_update(&md_ctx, header, header_len);
      }
      if (rc == 0) {
        rc = mbedtls_md_hmac_update(&md_ctx, nonce, SL_NONCE_SIZE);
      }
      if (rc == 0) {
        rc = mbedtls_md_hmac_update(&md_ctx, iv, SL_IV_SIZE);
      }
      if (rc == 0) {
        rc = mbedtls_md_hmac_update(&md_ctx, ct, ct_len);
      }
      if (rc == 0) {
        rc = mbedtls_md_hmac_finish(&md_ctx, full_mac);
      }
      if (rc == 0) {
        (void)memcpy(out_tag, full_mac, SL_MAC_TAG_SIZE);
        status = SL_OK;
      }
    }
  }

  if (ctx_initialized) {
    mbedtls_md_free(&md_ctx);
  }
  mbedtls_platform_zeroize(full_mac, sizeof(full_mac));

  return status;
}

/* Encrypt-then-MAC for BLE frames: AES-128-CBC (PKCS#7) + 16B truncated
 * HMAC-SHA256 */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_crypto API called by external modules and tests */
sl_status_t sl_crypto_etm_encrypt(const sl_keyset_t *keys,
                                  const uint8_t *header, size_t header_len,
                                  const uint8_t nonce[SL_NONCE_SIZE],
                                  const uint8_t *plaintext, size_t pt_len,
                                  uint8_t out_iv[SL_IV_SIZE], uint8_t *out_ct,
                                  size_t *out_ct_len,
                                  uint8_t out_tag[SL_MAC_TAG_SIZE]) {
  sl_status_t status = SL_OK;
  uint8_t iv_work[SL_IV_SIZE];
  size_t pad_len = 0U;
  size_t padded_len = 0U;
  bool inputs_valid = true;

  if ((keys == NULL) || (header == NULL) || (header_len == 0U) ||
      (nonce == NULL) || (out_iv == NULL) || (out_ct == NULL) ||
      (out_ct_len == NULL) || (out_tag == NULL)) {
    status = SL_ERR_INVALID_ARG;
    inputs_valid = false;
  } else if ((pt_len > 0U) && (plaintext == NULL)) {
    status = SL_ERR_INVALID_ARG;
    inputs_valid = false;
  } else {
    pad_len = SL_AES_BLOCK_SIZE - (pt_len % SL_AES_BLOCK_SIZE);
    if (pt_len > (SIZE_MAX - pad_len)) {
      status = SL_ERR_INVALID_ARG;
      inputs_valid = false;
    } else {
      padded_len = pt_len + pad_len;
      if (*out_ct_len < padded_len) {
        status = SL_ERR_BUFFER_TOO_SMALL;
        inputs_valid = false;
      }
    }
  }

  if (inputs_valid) {
    mbedtls_aes_context aes_ctx;
    uint8_t block[SL_AES_BLOCK_SIZE];
    bool aes_initialized = false;

    (void)memset(block, 0, sizeof(block));
    status = sl_crypto_random_bytes(out_iv, SL_IV_SIZE);
    if (status == SL_OK) {
      (void)memcpy(iv_work, out_iv, SL_IV_SIZE);
      mbedtls_aes_init(&aes_ctx);
      aes_initialized = true;

      if (mbedtls_aes_setkey_enc(&aes_ctx, keys->k_enc, 128U) != 0) {
        status = SL_ERR_CRYPTO_FAIL;
      }
    }

    if (status == SL_OK) {
      for (size_t offset = 0U; (offset < padded_len) && (status == SL_OK);
           offset += SL_AES_BLOCK_SIZE) {
        for (size_t b = 0U; b < SL_AES_BLOCK_SIZE; ++b) {
          const size_t pos = offset + b;
          if (pos < pt_len) {
            block[b] = plaintext[pos];
          } else {
            block[b] = (uint8_t)pad_len;
          }
        }
        if (mbedtls_aes_crypt_cbc(&aes_ctx, MBEDTLS_AES_ENCRYPT,
                                  SL_AES_BLOCK_SIZE, iv_work, block,
                                  &out_ct[offset]) != 0) {
          status = SL_ERR_CRYPTO_FAIL;
        }
      }
    }

    if (status == SL_OK) {
      status = sl_crypto_compute_etm_tag(keys->k_mac, header, header_len, nonce,
                                         out_iv, out_ct, padded_len, out_tag);
    }

    if (status == SL_OK) {
      *out_ct_len = padded_len;
    } else {
      mbedtls_platform_zeroize(out_ct, padded_len);
      mbedtls_platform_zeroize(out_tag, SL_MAC_TAG_SIZE);
      *out_ct_len = 0U;
    }

    if (aes_initialized) {
      mbedtls_aes_free(&aes_ctx);
    }
    mbedtls_platform_zeroize(block, sizeof(block));
    mbedtls_platform_zeroize(iv_work, sizeof(iv_work));
  }

  return status;
}

/* Verify HMAC Tag in constant time before decrypting AES-128-CBC */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_crypto API called by external modules and tests */
sl_status_t sl_crypto_etm_decrypt(const sl_keyset_t *keys,
                                  const uint8_t *header, size_t header_len,
                                  const uint8_t nonce[SL_NONCE_SIZE],
                                  const uint8_t iv[SL_IV_SIZE],
                                  const uint8_t *ct, size_t ct_len,
                                  const uint8_t tag[SL_MAC_TAG_SIZE],
                                  uint8_t *out_pt, size_t *out_pt_len) {
  sl_status_t status = SL_OK;
  uint8_t expected_tag[SL_MAC_TAG_SIZE];
  uint8_t iv_work[SL_IV_SIZE];
  uint8_t block[SL_AES_BLOCK_SIZE];
  bool inputs_valid = true;

  if ((keys == NULL) || (header == NULL) || (header_len == 0U) ||
      (nonce == NULL) || (iv == NULL) || (ct == NULL) || (tag == NULL) ||
      (out_pt == NULL) || (out_pt_len == NULL)) {
    status = SL_ERR_INVALID_ARG;
    inputs_valid = false;
  } else if ((ct_len < SL_AES_BLOCK_SIZE) ||
             ((ct_len % SL_AES_BLOCK_SIZE) != 0U)) {
    status = SL_ERR_INVALID_ARG;
    inputs_valid = false;
  } else {
    /* Verify Tag in constant time BEFORE any AES-128-CBC decryption */
    status = sl_crypto_compute_etm_tag(keys->k_mac, header, header_len, nonce,
                                       iv, ct, ct_len, expected_tag);
    if (status == SL_OK) {
      if (!sl_crypto_ct_equal(tag, expected_tag, SL_MAC_TAG_SIZE)) {
        status = SL_ERR_AUTH_FAIL;
      }
    }
    mbedtls_platform_zeroize(expected_tag, sizeof(expected_tag));
  }

  if (inputs_valid && (status == SL_OK)) {
    mbedtls_aes_context aes_ctx;
    size_t written_pt = 0U;

    (void)memcpy(iv_work, iv, SL_IV_SIZE);
    mbedtls_aes_init(&aes_ctx);

    if (mbedtls_aes_setkey_dec(&aes_ctx, keys->k_enc, 128U) != 0) {
      status = SL_ERR_CRYPTO_FAIL;
    }

    for (size_t offset = 0U; (offset < ct_len) && (status == SL_OK);
         offset += SL_AES_BLOCK_SIZE) {
      if (mbedtls_aes_crypt_cbc(&aes_ctx, MBEDTLS_AES_DECRYPT,
                                SL_AES_BLOCK_SIZE, iv_work, &ct[offset],
                                block) != 0) {
        status = SL_ERR_CRYPTO_FAIL;
      } else if ((offset + SL_AES_BLOCK_SIZE) < ct_len) {
        if ((offset + SL_AES_BLOCK_SIZE) > *out_pt_len) {
          status = SL_ERR_BUFFER_TOO_SMALL;
        } else {
          (void)memcpy(&out_pt[offset], block, SL_AES_BLOCK_SIZE);
          written_pt = offset + SL_AES_BLOCK_SIZE;
        }
      } else {
        /* Constant-time PKCS#7 padding validation on final block */
        const uint8_t pad_val = block[SL_AES_BLOCK_SIZE - 1U];
        const bool pad_in_range =
            (pad_val >= 1U) && (pad_val <= (uint8_t)SL_AES_BLOCK_SIZE);
        const size_t safe_pad = pad_in_range ? (size_t)pad_val : 1U;
        const size_t pad_start = SL_AES_BLOCK_SIZE - safe_pad;
        uint8_t diff_acc = 0U;

        for (size_t b = 0U; b < SL_AES_BLOCK_SIZE; ++b) {
          const uint8_t mask = (b >= pad_start) ? 0xFFU : 0x00U;
          const uint8_t diff = (uint8_t)(block[b] ^ pad_val);
          diff_acc = (uint8_t)(diff_acc | (uint8_t)(diff & mask));
        }

        if ((!pad_in_range) || (diff_acc != 0U)) {
          status = SL_ERR_AUTH_FAIL;
        } else {
          const size_t last_data_len = SL_AES_BLOCK_SIZE - safe_pad;
          const size_t total_pt_len = offset + last_data_len;

          if (total_pt_len > *out_pt_len) {
            status = SL_ERR_BUFFER_TOO_SMALL;
          } else {
            if (last_data_len > 0U) {
              (void)memcpy(&out_pt[offset], block, last_data_len);
            }
            written_pt = total_pt_len;
          }
        }
      }
    }

    if (status == SL_OK) {
      *out_pt_len = written_pt;
    } else {
      if (written_pt > 0U) {
        mbedtls_platform_zeroize(out_pt, written_pt);
      }
      *out_pt_len = 0U;
    }

    mbedtls_aes_free(&aes_ctx);
    mbedtls_platform_zeroize(block, sizeof(block));
    mbedtls_platform_zeroize(iv_work, sizeof(iv_work));
  }

  return status;
}

/* PBKDF2-HMAC-SHA256 (10,000 iterations) for 6-digit Master PIN */
/* cppcheck-suppress misra-c2012-8.7 ; public sl_crypto API called by external modules and tests */
sl_status_t sl_crypto_pbkdf2_sha256(const uint8_t *password, size_t pass_len,
                                    const uint8_t salt[SL_PBKDF2_SALT_SIZE],
                                    uint32_t iterations,
                                    uint8_t out_key[SL_PBKDF2_HASH_SIZE]) {
  sl_status_t status = SL_OK;

  if ((password == NULL) || (pass_len == 0U) || (salt == NULL) ||
      (iterations == 0U) || (out_key == NULL)) {
    status = SL_ERR_INVALID_ARG;
  } else {
    const int32_t rc = mbedtls_pkcs5_pbkdf2_hmac_ext(
        MBEDTLS_MD_SHA256, password, pass_len, salt, SL_PBKDF2_SALT_SIZE,
        iterations, SL_PBKDF2_HASH_SIZE, out_key);
    if (rc != 0) {
      mbedtls_platform_zeroize(out_key, SL_PBKDF2_HASH_SIZE);
      status = SL_ERR_CRYPTO_FAIL;
    }
  }

  return status;
}

/* Constant-time byte array comparison (timing attack mitigation) */
/* cppcheck-suppress staticFunction ; public sl_crypto API */
bool sl_crypto_ct_equal(const uint8_t *a, const uint8_t *b, size_t len) {
  bool equal = false;

  if ((a != NULL) && (b != NULL) && (len > 0U)) {
    volatile uint8_t diff = 0U;

    for (size_t i = 0U; i < len; ++i) {
      diff = (uint8_t)(diff | (uint8_t)(a[i] ^ b[i]));
    }
    equal = (diff == 0U);
  }

  return equal;
}
