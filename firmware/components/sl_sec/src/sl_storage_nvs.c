/**
 * @file sl_storage_nvs.c
 * @brief Non-volatile storage backend implementation on ESP-IDF NVS Flash.
 *
 * @note Persists data across three dedicated NVS namespaces:
 *       - `"sl_sec"` : `Master_Seed`, `device_id`, Master PIN PBKDF2 salt/hash,
 *                      DS3231 `last_valid_utc` / `rtc_trusted`, and `anchor_chain_hash`.
 *       - `"sl_pin"` : Active Whitelist W (max 199), Used OTP U (max 32), Blacklist B (max 32).
 *       - `"sl_log"` : 200-entry 20-byte hash-chained Audit Log ring buffer + metadata.
 * @note All large array scratch buffers are statically allocated at file scope to avoid
 *       FreeRTOS stack overflow. Every write/erase calls `nvs_commit()` immediately.
 */

#include "esp_err.h"
#include "mbedtls/platform_util.h"
#include "nvs.h"
#include "nvs_flash.h"
#include "sl_storage.h"
#include <string.h>

/** @brief NVS namespace storing device root secrets, RTC state, and anchor hash. */
#define NVS_NS_SEC "sl_sec"

/** @brief NVS namespace storing Active Whitelist W, Used OTP U, and Blacklist B. */
#define NVS_NS_PIN "sl_pin"

/** @brief NVS namespace storing the 200-record Audit Log ring buffer. */
#define NVS_NS_LOG "sl_log"

/** @brief Byte offset of the 8-byte `chain_hash` inside a 20-byte Audit Log record. */
#define NVS_LOG_CHAIN_OFFSET (SL_LOG_RECORD_SIZE - SL_CHAIN_HASH_SIZE)

/**
 * @brief Persistent ring-buffer index metadata stored under NVS key `"hdr"`.
 */
typedef struct {
    uint16_t head;  /**< Ring index of the oldest stored Audit Log record. */
    uint16_t count; /**< Total active records currently stored in `[0, 200]`. */
} nvs_log_hdr_t;

/* Static scratch buffers to protect FreeRTOS task stacks during NVS blob I/O */
static sl_whitelist_entry_t s_nvs_wl_buf[SL_WHITELIST_MAX_ITEMS];
static sl_used_otp_entry_t  s_nvs_otp_buf[SL_USED_OTP_MAX_ITEMS];
static sl_blacklist_entry_t s_nvs_bl_buf[SL_BLACKLIST_MAX_ITEMS];
static uint8_t              s_nvs_log_ring[SL_AUDIT_LOG_MAX_ITEMS][SL_LOG_RECORD_SIZE];

/**
 * @brief Constant-time-safe byte slice equality helper for NVS table lookups.
 *
 * @param[in] a    First byte buffer.
 * @param[in] b    Second byte buffer.
 * @param[in] len  Number of bytes to compare.
 *
 * @return `true` if all `len` bytes match, `false` otherwise.
 */
static bool nvs_bytes_equal(const uint8_t *a, const uint8_t *b, size_t len)
{
    uint8_t diff = 0U;

    for (size_t i = 0U; i < len; ++i)
    {
        diff = (uint8_t)(diff | (uint8_t)(a[i] ^ b[i]));
    }

    return (diff == 0U);
}

/**
 * @brief Load a variable-length array blob from an open NVS namespace.
 *
 * @param[in]  handle     Open NVS handle.
 * @param[in]  key        NVS blob key name.
 * @param[out] out_buf    Destination buffer receiving blob contents.
 * @param[in]  elem_size  Size of a single element in bytes (`> 0`).
 * @param[in]  max_elems  Maximum number of elements `out_buf` can hold.
 * @param[out] out_count  Actual number of elements loaded (`0` if key not found).
 *
 * @return `SL_OK` on success or key absent; `SL_ERR_STORAGE_IO` on NVS corruption/error.
 */
static sl_status_t nvs_load_array_blob(nvs_handle_t handle,
                                       const char *key,
                                       void *out_buf,
                                       size_t elem_size,
                                       uint16_t max_elems,
                                       uint16_t *out_count)
{
    sl_status_t status = SL_OK;
    size_t blob_len = 0U;
    esp_err_t err = nvs_get_blob(handle, key, NULL, &blob_len);

    if (err == ESP_ERR_NVS_NOT_FOUND)
    {
        *out_count = 0U;
    }
    else if (err != ESP_OK)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        const size_t max_bytes = (size_t)max_elems * elem_size;
        if ((blob_len > max_bytes) || ((blob_len % elem_size) != 0U))
        {
            status = SL_ERR_STORAGE_IO;
        }
        else if (blob_len == 0U)
        {
            *out_count = 0U;
        }
        else
        {
            err = nvs_get_blob(handle, key, out_buf, &blob_len);
            if (err != ESP_OK)
            {
                status = SL_ERR_STORAGE_IO;
            }
            else
            {
                *out_count = (uint16_t)(blob_len / elem_size);
            }
        }
    }

    return status;
}

/**
 * @brief Save a variable-length array blob to an open NVS namespace and commit immediately.
 *
 * @param[in] handle     Open read-write NVS handle.
 * @param[in] key        NVS blob key name.
 * @param[in] buf        Source array buffer.
 * @param[in] elem_size  Size of one array element in bytes.
 * @param[in] count      Number of valid elements in `buf` (erases key when `0`).
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on NVS write or commit failure.
 */
static sl_status_t nvs_save_array_blob(nvs_handle_t handle,
                                       const char *key,
                                       const void *buf,
                                       size_t elem_size,
                                       uint16_t count)
{
    sl_status_t status = SL_OK;
    esp_err_t err = ESP_OK;

    if (count == 0U)
    {
        err = nvs_erase_key(handle, key);
        if ((err != ESP_OK) && (err != ESP_ERR_NVS_NOT_FOUND))
        {
            status = SL_ERR_STORAGE_IO;
        }
    }
    else
    {
        err = nvs_set_blob(handle, key, buf, (size_t)count * elem_size);
        if (err != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
    }

    if ((status == SL_OK) && (nvs_commit(handle) != ESP_OK))
    {
        status = SL_ERR_STORAGE_IO;
    }

    return status;
}

/**
 * @brief Erase all keys in a single NVS namespace and commit the change.
 *
 * @param[in] ns_name  Null-terminated NVS namespace string.
 *
 * @return `SL_OK` on success (or absent namespace); `SL_ERR_STORAGE_IO` on error.
 */
static sl_status_t nvs_erase_namespace(const char *ns_name)
{
    sl_status_t status = SL_OK;
    nvs_handle_t handle = 0U;
    esp_err_t err = nvs_open(ns_name, NVS_READWRITE, &handle);

    if (err == ESP_ERR_NVS_NOT_FOUND)
    {
        status = SL_OK;
    }
    else if (err != ESP_OK)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        if (nvs_erase_all(handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else if (nvs_commit(handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            status = SL_OK;
        }
        nvs_close(handle);
    }

    return status;
}

/**
 * @brief Load Audit Log header and ring-buffer entries from `NVS_NS_LOG`.
 *
 * @param[in]  handle   Open NVS handle on `NVS_NS_LOG`.
 * @param[out] out_hdr  Loaded header metadata (`{0, 0}` if not yet initialized).
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on read error or corrupt sizes.
 */
static sl_status_t nvs_load_log_state(nvs_handle_t handle, nvs_log_hdr_t *out_hdr)
{
    sl_status_t status = SL_OK;
    size_t hdr_len = sizeof(nvs_log_hdr_t);
    esp_err_t err = nvs_get_blob(handle, "hdr", out_hdr, &hdr_len);

    if (err == ESP_ERR_NVS_NOT_FOUND)
    {
        out_hdr->head = 0U;
        out_hdr->count = 0U;
        (void)memset(s_nvs_log_ring, 0, sizeof(s_nvs_log_ring));
    }
    else if ((err != ESP_OK) || (hdr_len != sizeof(nvs_log_hdr_t)) ||
             (out_hdr->count > (uint16_t)SL_AUDIT_LOG_MAX_ITEMS) ||
             (out_hdr->head >= (uint16_t)SL_AUDIT_LOG_MAX_ITEMS))
    {
        status = SL_ERR_STORAGE_IO;
    }
    else if (out_hdr->count > 0U)
    {
        size_t ring_len = sizeof(s_nvs_log_ring);
        const size_t expected_len = (size_t)out_hdr->count * SL_LOG_RECORD_SIZE;
        err = nvs_get_blob(handle, "ring", s_nvs_log_ring, &ring_len);
        if ((err != ESP_OK) || (ring_len != expected_len))
        {
            status = SL_ERR_STORAGE_IO;
        }
    }
    else
    {
        (void)memset(s_nvs_log_ring, 0, sizeof(s_nvs_log_ring));
    }

    return status;
}

/**
 * @brief Initialize the ESP-IDF NVS Flash partition (dev default: unencrypted NVS).
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on NVS initialization error.
 */
static sl_status_t nvs_storage_init(void)
{
    esp_err_t err = ESP_OK;

#ifdef CONFIG_SL_NVS_ENCRYPTION
    nvs_sec_cfg_t sec_cfg;
    const esp_partition_t *key_part =
        esp_partition_find_first(ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_DATA_NVS_KEYS, NULL);
    if (key_part == NULL)
    {
        err = ESP_ERR_NVS_PART_NOT_FOUND;
    }
    else
    {
        err = nvs_flash_read_security_cfg(key_part, &sec_cfg);
        if (err == ESP_OK)
        {
            err = nvs_flash_secure_init(&sec_cfg);
        }
        mbedtls_platform_zeroize(&sec_cfg, sizeof(sec_cfg));
    }
#else
    err = nvs_flash_init();
    if ((err == ESP_ERR_NVS_NO_FREE_PAGES) || (err == ESP_ERR_NVS_NEW_VERSION_FOUND))
    {
        if (nvs_flash_erase() == ESP_OK)
        {
            err = nvs_flash_init();
        }
        else
        {
            err = ESP_FAIL;
        }
    }
#endif

    return (err == ESP_OK) ? SL_OK : SL_ERR_STORAGE_IO;
}

/**
 * @brief Persist the 32-byte `Master_Seed` and 32-bit `device_id` to `"sl_sec"`.
 */
static sl_status_t nvs_storage_save_master_seed(const uint8_t seed[SL_KEY_SIZE_32B],
                                                uint32_t device_id)
{
    sl_status_t status = SL_OK;

    if (seed == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            if ((nvs_set_blob(handle, "seed", seed, SL_KEY_SIZE_32B) != ESP_OK) ||
                (nvs_set_u32(handle, "dev_id", device_id) != ESP_OK) ||
                (nvs_commit(handle) != ESP_OK))
            {
                status = SL_ERR_STORAGE_IO;
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Load the persisted `Master_Seed` and `device_id` from `"sl_sec"`.
 */
static sl_status_t nvs_storage_load_master_seed(uint8_t out_seed[SL_KEY_SIZE_32B],
                                                uint32_t *out_device_id)
{
    sl_status_t status = SL_OK;

    if ((out_seed == NULL) || (out_device_id == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_SEC, NVS_READONLY, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            size_t len = SL_KEY_SIZE_32B;
            uint32_t dev_id = 0U;

            if ((nvs_get_blob(handle, "seed", out_seed, &len) != ESP_OK) ||
                (len != SL_KEY_SIZE_32B) || (nvs_get_u32(handle, "dev_id", &dev_id) != ESP_OK))
            {
                status = SL_ERR_STORAGE_IO;
            }
            else
            {
                *out_device_id = dev_id;
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Erase all persisted secrets, PIN lists, RTC state, and Audit Logs across all 3 namespaces.
 */
static sl_status_t nvs_storage_wipe_all_credentials(void)
{
    sl_status_t status = nvs_erase_namespace(NVS_NS_SEC);

    if (status == SL_OK)
    {
        status = nvs_erase_namespace(NVS_NS_PIN);
    }
    if (status == SL_OK)
    {
        status = nvs_erase_namespace(NVS_NS_LOG);
    }

    mbedtls_platform_zeroize(s_nvs_wl_buf, sizeof(s_nvs_wl_buf));
    mbedtls_platform_zeroize(s_nvs_otp_buf, sizeof(s_nvs_otp_buf));
    mbedtls_platform_zeroize(s_nvs_bl_buf, sizeof(s_nvs_bl_buf));
    mbedtls_platform_zeroize(s_nvs_log_ring, sizeof(s_nvs_log_ring));

    return status;
}

/**
 * @brief Persist the Master PIN PBKDF2 salt (16B) and hash (32B) to `"sl_sec"`.
 */
static sl_status_t nvs_storage_save_master_pin_hash(const uint8_t salt[SL_PBKDF2_SALT_SIZE],
                                                    const uint8_t hash[SL_PBKDF2_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if ((salt == NULL) || (hash == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            if ((nvs_set_blob(handle, "mpin_salt", salt, SL_PBKDF2_SALT_SIZE) != ESP_OK) ||
                (nvs_set_blob(handle, "mpin_hash", hash, SL_PBKDF2_HASH_SIZE) != ESP_OK) ||
                (nvs_commit(handle) != ESP_OK))
            {
                status = SL_ERR_STORAGE_IO;
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Load the Master PIN PBKDF2 salt (16B) and hash (32B) from `"sl_sec"`.
 */
static sl_status_t nvs_storage_load_master_pin_hash(uint8_t out_salt[SL_PBKDF2_SALT_SIZE],
                                                    uint8_t out_hash[SL_PBKDF2_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if ((out_salt == NULL) || (out_hash == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_SEC, NVS_READONLY, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            size_t salt_len = SL_PBKDF2_SALT_SIZE;
            size_t hash_len = SL_PBKDF2_HASH_SIZE;

            if ((nvs_get_blob(handle, "mpin_salt", out_salt, &salt_len) != ESP_OK) ||
                (salt_len != SL_PBKDF2_SALT_SIZE) ||
                (nvs_get_blob(handle, "mpin_hash", out_hash, &hash_len) != ESP_OK) ||
                (hash_len != SL_PBKDF2_HASH_SIZE))
            {
                status = SL_ERR_STORAGE_IO;
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Persist DS3231 anti-tamper watermark (`last_valid_utc`) and `rtc_trusted` flag.
 */
static sl_status_t nvs_storage_save_rtc_state(uint32_t last_valid_utc, bool rtc_trusted)
{
    sl_status_t status = SL_OK;
    nvs_handle_t handle = 0U;

    if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        const uint8_t trusted_u8 = rtc_trusted ? 1U : 0U;

        if ((nvs_set_u32(handle, "rtc_utc", last_valid_utc) != ESP_OK) ||
            (nvs_set_u8(handle, "rtc_trust", trusted_u8) != ESP_OK) ||
            (nvs_commit(handle) != ESP_OK))
        {
            status = SL_ERR_STORAGE_IO;
        }
        nvs_close(handle);
    }

    return status;
}

/**
 * @brief Load persisted DS3231 anti-tamper watermark and trust flag.
 */
static sl_status_t nvs_storage_load_rtc_state(uint32_t *out_last_valid_utc,
                                              bool *out_rtc_trusted)
{
    sl_status_t status = SL_OK;

    if ((out_last_valid_utc == NULL) || (out_rtc_trusted == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_SEC, NVS_READONLY, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            uint32_t utc_val = 0U;
            uint8_t trusted_u8 = 0U;

            if ((nvs_get_u32(handle, "rtc_utc", &utc_val) != ESP_OK) ||
                (nvs_get_u8(handle, "rtc_trust", &trusted_u8) != ESP_OK))
            {
                status = SL_ERR_STORAGE_IO;
            }
            else
            {
                *out_last_valid_utc = utc_val;
                *out_rtc_trusted = (trusted_u8 != 0U);
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Save the 8-byte anchor chain hash for Audit Log ring buffer wrap-around.
 */
static sl_status_t nvs_storage_save_anchor_chain_hash(const uint8_t anchor[SL_CHAIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if (anchor == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            if ((nvs_set_blob(handle, "anchor", anchor, SL_CHAIN_HASH_SIZE) != ESP_OK) ||
                (nvs_commit(handle) != ESP_OK))
            {
                status = SL_ERR_STORAGE_IO;
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Load the 8-byte Audit Log anchor chain hash from NVS (zeros if never set).
 */
static sl_status_t nvs_storage_load_anchor_chain_hash(uint8_t out_anchor[SL_CHAIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if (out_anchor == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        const esp_err_t open_err = nvs_open(NVS_NS_SEC, NVS_READONLY, &handle);

        if (open_err == ESP_ERR_NVS_NOT_FOUND)
        {
            (void)memset(out_anchor, 0, SL_CHAIN_HASH_SIZE);
        }
        else if (open_err != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            size_t len = SL_CHAIN_HASH_SIZE;
            const esp_err_t get_err = nvs_get_blob(handle, "anchor", out_anchor, &len);

            if (get_err == ESP_ERR_NVS_NOT_FOUND)
            {
                (void)memset(out_anchor, 0, SL_CHAIN_HASH_SIZE);
            }
            else if ((get_err != ESP_OK) || (len != SL_CHAIN_HASH_SIZE))
            {
                status = SL_ERR_STORAGE_IO;
            }
            else
            {
                status = SL_OK;
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Append a serialized 20-byte hash-chained Audit Log record to the ring buffer.
 */
static sl_status_t nvs_storage_log_append(const uint8_t raw_record[SL_LOG_RECORD_SIZE])
{
    sl_status_t status = SL_OK;

    if (raw_record == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_LOG, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            nvs_log_hdr_t hdr = {0U, 0U};
            uint8_t evicted_anchor[SL_CHAIN_HASH_SIZE];
            bool anchor_updated = false;

            status = nvs_load_log_state(handle, &hdr);
            if (status == SL_OK)
            {
                if (hdr.count < (uint16_t)SL_AUDIT_LOG_MAX_ITEMS)
                {
                    const size_t write_idx =
                        ((size_t)hdr.head + (size_t)hdr.count) % SL_AUDIT_LOG_MAX_ITEMS;
                    (void)memcpy(s_nvs_log_ring[write_idx], raw_record, SL_LOG_RECORD_SIZE);
                    hdr.count = (uint16_t)(hdr.count + 1U);
                }
                else
                {
                    (void)memcpy(evicted_anchor,
                                 &s_nvs_log_ring[hdr.head][NVS_LOG_CHAIN_OFFSET],
                                 SL_CHAIN_HASH_SIZE);
                    (void)memcpy(s_nvs_log_ring[hdr.head], raw_record, SL_LOG_RECORD_SIZE);
                    hdr.head = (uint16_t)(((size_t)hdr.head + 1U) % SL_AUDIT_LOG_MAX_ITEMS);
                    anchor_updated = true;
                }

                if ((nvs_set_blob(handle, "ring", s_nvs_log_ring,
                                  (size_t)hdr.count * SL_LOG_RECORD_SIZE) != ESP_OK) ||
                    (nvs_set_blob(handle, "hdr", &hdr, sizeof(hdr)) != ESP_OK) ||
                    (nvs_commit(handle) != ESP_OK))
                {
                    status = SL_ERR_STORAGE_IO;
                }
            }
            nvs_close(handle);

            if ((status == SL_OK) && anchor_updated)
            {
                status = nvs_storage_save_anchor_chain_hash(evicted_anchor);
            }
        }
    }

    return status;
}

/**
 * @brief Read up to `max_count` Audit Log records starting at logical index `start_idx`.
 */
static sl_status_t nvs_storage_log_get_page(uint16_t start_idx,
                                            uint8_t max_count,
                                            uint8_t *out_records,
                                            uint8_t *out_count,
                                            bool *out_has_more)
{
    sl_status_t status = SL_OK;

    if ((out_records == NULL) || (out_count == NULL) || (out_has_more == NULL) ||
        (max_count == 0U))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        const esp_err_t open_err = nvs_open(NVS_NS_LOG, NVS_READONLY, &handle);

        if (open_err == ESP_ERR_NVS_NOT_FOUND)
        {
            *out_count = 0U;
            *out_has_more = false;
        }
        else if (open_err != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            nvs_log_hdr_t hdr = {0U, 0U};
            status = nvs_load_log_state(handle, &hdr);
            if (status == SL_OK)
            {
                if (start_idx >= hdr.count)
                {
                    *out_count = 0U;
                    *out_has_more = false;
                }
                else
                {
                    const uint8_t capped = (max_count > (uint8_t)SL_LOGS_PER_PAGE)
                                               ? (uint8_t)SL_LOGS_PER_PAGE
                                               : max_count;
                    const size_t avail = (size_t)hdr.count - (size_t)start_idx;
                    const uint8_t to_copy = (avail < (size_t)capped) ? (uint8_t)avail : capped;

                    for (uint8_t i = 0U; i < to_copy; ++i)
                    {
                        const size_t ring_idx =
                            ((size_t)hdr.head + (size_t)start_idx + (size_t)i) %
                            SL_AUDIT_LOG_MAX_ITEMS;
                        (void)memcpy(&out_records[(size_t)i * SL_LOG_RECORD_SIZE],
                                     s_nvs_log_ring[ring_idx], SL_LOG_RECORD_SIZE);
                    }

                    *out_count = to_copy;
                    *out_has_more = (((size_t)start_idx + (size_t)to_copy) < (size_t)hdr.count);
                }
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Retrieve the 8-byte `chain_hash` of the most recently appended Audit Log record.
 */
static sl_status_t nvs_storage_log_get_last_chain_hash(uint8_t out_hash[SL_CHAIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if (out_hash == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        const esp_err_t open_err = nvs_open(NVS_NS_LOG, NVS_READONLY, &handle);

        if (open_err == ESP_ERR_NVS_NOT_FOUND)
        {
            (void)memset(out_hash, 0, SL_CHAIN_HASH_SIZE);
        }
        else if (open_err != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            nvs_log_hdr_t hdr = {0U, 0U};
            status = nvs_load_log_state(handle, &hdr);
            if (status == SL_OK)
            {
                if (hdr.count == 0U)
                {
                    (void)memset(out_hash, 0, SL_CHAIN_HASH_SIZE);
                }
                else
                {
                    const size_t last_idx =
                        ((size_t)hdr.head + (size_t)hdr.count - 1U) % SL_AUDIT_LOG_MAX_ITEMS;
                    (void)memcpy(out_hash, &s_nvs_log_ring[last_idx][NVS_LOG_CHAIN_OFFSET],
                                 SL_CHAIN_HASH_SIZE);
                }
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Return the total number of Audit Log records stored in the ring buffer.
 */
static uint16_t nvs_storage_log_get_total_count(void)
{
    uint16_t total = 0U;
    nvs_handle_t handle = 0U;

    if (nvs_open(NVS_NS_LOG, NVS_READONLY, &handle) == ESP_OK)
    {
        nvs_log_hdr_t hdr = {0U, 0U};
        size_t hdr_len = sizeof(hdr);

        if ((nvs_get_blob(handle, "hdr", &hdr, &hdr_len) == ESP_OK) &&
            (hdr_len == sizeof(hdr)) && (hdr.count <= (uint16_t)SL_AUDIT_LOG_MAX_ITEMS))
        {
            total = hdr.count;
        }
        nvs_close(handle);
    }

    return total;
}

/**
 * @brief Look up an entry in Active Whitelist W by its 8-byte PIN hash.
 */
static sl_status_t nvs_storage_wl_find(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                       sl_whitelist_entry_t *out_entry)
{
    sl_status_t status = SL_ERR_AUTH_FAIL;

    if ((pin_hash == NULL) || (out_entry == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        const esp_err_t open_err = nvs_open(NVS_NS_PIN, NVS_READONLY, &handle);

        if (open_err == ESP_ERR_NVS_NOT_FOUND)
        {
            status = SL_ERR_AUTH_FAIL;
        }
        else if (open_err != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            uint16_t count = 0U;
            const sl_status_t load_st = nvs_load_array_blob(
                handle, "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t), SL_WHITELIST_MAX_ITEMS,
                &count);
            if (load_st != SL_OK)
            {
                status = load_st;
            }
            else
            {
                for (uint16_t i = 0U; i < count; ++i)
                {
                    if (nvs_bytes_equal(s_nvs_wl_buf[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
                    {
                        *out_entry = s_nvs_wl_buf[i];
                        status = SL_OK;
                        break;
                    }
                }
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Insert or update an entry in Active Whitelist W (max 199 entries).
 */
static sl_status_t nvs_storage_wl_upsert(const sl_whitelist_entry_t *entry)
{
    sl_status_t status = SL_OK;

    if (entry == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            uint16_t count = 0U;
            status = nvs_load_array_blob(handle, "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t),
                                         SL_WHITELIST_MAX_ITEMS, &count);
            if (status == SL_OK)
            {
                bool updated = false;
                for (uint16_t i = 0U; i < count; ++i)
                {
                    if (nvs_bytes_equal(s_nvs_wl_buf[i].pin_hash, entry->pin_hash,
                                        SL_PIN_HASH_SIZE))
                    {
                        s_nvs_wl_buf[i] = *entry;
                        updated = true;
                        break;
                    }
                }

                if (!updated)
                {
                    if (count >= (uint16_t)SL_WHITELIST_MAX_ITEMS)
                    {
                        status = SL_ERR_STORAGE_FULL;
                    }
                    else
                    {
                        s_nvs_wl_buf[count] = *entry;
                        count = (uint16_t)(count + 1U);
                    }
                }

                if (status == SL_OK)
                {
                    status = nvs_save_array_blob(handle, "wl", s_nvs_wl_buf,
                                                 sizeof(sl_whitelist_entry_t), count);
                }
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Remove expired Duration entries (`end_hour_utc <= now_hour_utc`) from Whitelist W.
 */
static sl_status_t nvs_storage_wl_purge_expired(uint32_t now_hour_utc)
{
    sl_status_t status = SL_OK;
    nvs_handle_t handle = 0U;
    const esp_err_t open_err = nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle);

    if (open_err == ESP_ERR_NVS_NOT_FOUND)
    {
        status = SL_OK;
    }
    else if (open_err != ESP_OK)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        uint16_t count = 0U;
        status = nvs_load_array_blob(handle, "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t),
                                     SL_WHITELIST_MAX_ITEMS, &count);
        if (status == SL_OK)
        {
            uint16_t write_idx = 0U;
            for (uint16_t i = 0U; i < count; ++i)
            {
                const sl_whitelist_entry_t *cur = &s_nvs_wl_buf[i];
                const bool is_perm = (cur->pin_type == (uint8_t)SL_PIN_TYPE_PERMANENT) ||
                                     (cur->end_hour_utc == 0xFFFFFFFFU);
                if (is_perm || (cur->end_hour_utc > now_hour_utc))
                {
                    if (write_idx != i)
                    {
                        s_nvs_wl_buf[write_idx] = *cur;
                    }
                    write_idx = (uint16_t)(write_idx + 1U);
                }
            }

            if (write_idx != count)
            {
                status = nvs_save_array_blob(handle, "wl", s_nvs_wl_buf,
                                             sizeof(sl_whitelist_entry_t), write_idx);
            }
        }
        nvs_close(handle);
    }

    return status;
}

/**
 * @brief Check whether a One-time PIN hash is already recorded in Used Set U.
 */
static bool nvs_storage_otp_is_used(const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    bool found = false;

    if (pin_hash != NULL)
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_PIN, NVS_READONLY, &handle) == ESP_OK)
        {
            uint16_t count = 0U;
            if (nvs_load_array_blob(handle, "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t),
                                    SL_USED_OTP_MAX_ITEMS, &count) == SL_OK)
            {
                for (uint16_t i = 0U; i < count; ++i)
                {
                    if (nvs_bytes_equal(s_nvs_otp_buf[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
                    {
                        found = true;
                        break;
                    }
                }
            }
            nvs_close(handle);
        }
    }

    return found;
}

/**
 * @brief Record a consumed One-time PIN in Used Set U (max 32 entries).
 */
static sl_status_t nvs_storage_otp_mark_used(const sl_used_otp_entry_t *entry)
{
    sl_status_t status = SL_OK;

    if (entry == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            uint16_t count = 0U;
            status = nvs_load_array_blob(handle, "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t),
                                         SL_USED_OTP_MAX_ITEMS, &count);
            if (status == SL_OK)
            {
                bool exists = false;
                for (uint16_t i = 0U; i < count; ++i)
                {
                    if (nvs_bytes_equal(s_nvs_otp_buf[i].pin_hash, entry->pin_hash,
                                        SL_PIN_HASH_SIZE))
                    {
                        s_nvs_otp_buf[i] = *entry;
                        exists = true;
                        break;
                    }
                }

                if (!exists)
                {
                    if (count >= (uint16_t)SL_USED_OTP_MAX_ITEMS)
                    {
                        status = SL_ERR_STORAGE_FULL;
                    }
                    else
                    {
                        s_nvs_otp_buf[count] = *entry;
                        count = (uint16_t)(count + 1U);
                    }
                }

                if (status == SL_OK)
                {
                    status = nvs_save_array_blob(handle, "otp", s_nvs_otp_buf,
                                                 sizeof(sl_used_otp_entry_t), count);
                }
            }
            nvs_close(handle);
        }
    }

    return status;
}

/**
 * @brief Remove expired entries (`expire_hour_utc <= now_hour_utc`) from Used Set U.
 */
static sl_status_t nvs_storage_otp_purge_expired(uint32_t now_hour_utc)
{
    sl_status_t status = SL_OK;
    nvs_handle_t handle = 0U;
    const esp_err_t open_err = nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle);

    if (open_err == ESP_ERR_NVS_NOT_FOUND)
    {
        status = SL_OK;
    }
    else if (open_err != ESP_OK)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        uint16_t count = 0U;
        status = nvs_load_array_blob(handle, "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t),
                                     SL_USED_OTP_MAX_ITEMS, &count);
        if (status == SL_OK)
        {
            uint16_t write_idx = 0U;
            for (uint16_t i = 0U; i < count; ++i)
            {
                if (s_nvs_otp_buf[i].expire_hour_utc > now_hour_utc)
                {
                    if (write_idx != i)
                    {
                        s_nvs_otp_buf[write_idx] = s_nvs_otp_buf[i];
                    }
                    write_idx = (uint16_t)(write_idx + 1U);
                }
            }

            if (write_idx != count)
            {
                status = nvs_save_array_blob(handle, "otp", s_nvs_otp_buf,
                                             sizeof(sl_used_otp_entry_t), write_idx);
            }
        }
        nvs_close(handle);
    }

    return status;
}

/**
 * @brief Check whether an Offline PIN hash has been revoked in Blacklist B.
 */
static bool nvs_storage_bl_is_revoked(const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    bool revoked = false;

    if (pin_hash != NULL)
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_PIN, NVS_READONLY, &handle) == ESP_OK)
        {
            uint16_t count = 0U;
            if (nvs_load_array_blob(handle, "bl", s_nvs_bl_buf, sizeof(sl_blacklist_entry_t),
                                    SL_BLACKLIST_MAX_ITEMS, &count) == SL_OK)
            {
                for (uint16_t i = 0U; i < count; ++i)
                {
                    if (nvs_bytes_equal(s_nvs_bl_buf[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
                    {
                        revoked = true;
                        break;
                    }
                }
            }
            nvs_close(handle);
        }
    }

    return revoked;
}

/**
 * @brief Add an Offline PIN hash to Blacklist B (max 32 entries).
 */
static sl_status_t nvs_storage_bl_add(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                      uint32_t expire_hour_utc)
{
    sl_status_t status = SL_OK;

    if (pin_hash == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else
    {
        nvs_handle_t handle = 0U;
        if (nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle) != ESP_OK)
        {
            status = SL_ERR_STORAGE_IO;
        }
        else
        {
            uint16_t count = 0U;
            status = nvs_load_array_blob(handle, "bl", s_nvs_bl_buf, sizeof(sl_blacklist_entry_t),
                                         SL_BLACKLIST_MAX_ITEMS, &count);
            if (status == SL_OK)
            {
                bool updated = false;
                for (uint16_t i = 0U; i < count; ++i)
                {
                    if (nvs_bytes_equal(s_nvs_bl_buf[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
                    {
                        s_nvs_bl_buf[i].expire_hour_utc = expire_hour_utc;
                        updated = true;
                        break;
                    }
                }

                if (!updated)
                {
                    if (count >= (uint16_t)SL_BLACKLIST_MAX_ITEMS)
                    {
                        status = SL_ERR_STORAGE_FULL;
                    }
                    else
                    {
                        (void)memcpy(s_nvs_bl_buf[count].pin_hash, pin_hash, SL_PIN_HASH_SIZE);
                        s_nvs_bl_buf[count].expire_hour_utc = expire_hour_utc;
                        count = (uint16_t)(count + 1U);
                    }
                }

                if (status == SL_OK)
                {
                    status = nvs_save_array_blob(handle, "bl", s_nvs_bl_buf,
                                                 sizeof(sl_blacklist_entry_t), count);
                }
            }
            nvs_close(handle);
        }
    }

    return status;
}

static const sl_storage_if_t sl_storage_nvs_if = {
    .init = nvs_storage_init,
    .save_master_seed = nvs_storage_save_master_seed,
    .load_master_seed = nvs_storage_load_master_seed,
    .wipe_all_credentials = nvs_storage_wipe_all_credentials,
    .save_master_pin_hash = nvs_storage_save_master_pin_hash,
    .load_master_pin_hash = nvs_storage_load_master_pin_hash,
    .save_rtc_state = nvs_storage_save_rtc_state,
    .load_rtc_state = nvs_storage_load_rtc_state,
    .save_anchor_chain_hash = nvs_storage_save_anchor_chain_hash,
    .load_anchor_chain_hash = nvs_storage_load_anchor_chain_hash,
    .log_append = nvs_storage_log_append,
    .log_get_page = nvs_storage_log_get_page,
    .log_get_last_chain_hash = nvs_storage_log_get_last_chain_hash,
    .log_get_total_count = nvs_storage_log_get_total_count,
    .wl_find = nvs_storage_wl_find,
    .wl_upsert = nvs_storage_wl_upsert,
    .wl_purge_expired = nvs_storage_wl_purge_expired,
    .otp_is_used = nvs_storage_otp_is_used,
    .otp_mark_used = nvs_storage_otp_mark_used,
    .otp_purge_expired = nvs_storage_otp_purge_expired,
    .bl_is_revoked = nvs_storage_bl_is_revoked,
    .bl_add = nvs_storage_bl_add};

/**
 * @brief Return the default ESP-IDF NVS Flash storage implementation (`sl_storage_nvs.c`).
 *
 * @return Pointer to a static, immutable `sl_storage_if_t` instance.
 */
const sl_storage_if_t *sl_storage_esp_nvs_get(void)
{
    return &sl_storage_nvs_if;
}
