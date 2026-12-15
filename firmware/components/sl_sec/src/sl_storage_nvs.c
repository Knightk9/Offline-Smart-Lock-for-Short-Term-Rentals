/**
 * @file sl_storage_nvs.c
 * @brief Non-volatile storage backend implementation on ESP-IDF NVS Flash.
 *
 * @note Persists data across three namespaces: `"sl_sec"` (secrets/RTC/anchor),
 *       `"sl_pin"` (Whitelist W, Used OTP U, Blacklist B), and `"sl_log"` (200-entry
 *       hash-chained Audit Log ring buffer). Every write/erase calls `nvs_commit()`.
 */

#include "esp_err.h"
#include "mbedtls/platform_util.h"
#include "nvs.h"
#include "nvs_flash.h"
#include "sl_storage.h"
#include <stddef.h>
#include <string.h>

#define NVS_NS_SEC           "sl_sec"
#define NVS_NS_PIN           "sl_pin"
#define NVS_NS_LOG           "sl_log"
#define NVS_LOG_CHAIN_OFFSET (SL_LOG_RECORD_SIZE - SL_CHAIN_HASH_SIZE)

_Static_assert(offsetof(sl_whitelist_entry_t, pin_hash) == 0U, "wl pin_hash must be at offset 0");
_Static_assert(offsetof(sl_used_otp_entry_t, pin_hash) == 0U, "otp pin_hash must be at offset 0");
_Static_assert(offsetof(sl_blacklist_entry_t, pin_hash) == 0U, "bl pin_hash must be at offset 0");

typedef struct {
    uint16_t head;
    uint16_t count;
} nvs_log_hdr_t;

/* Static scratch buffers to protect FreeRTOS task stacks during NVS blob I/O */
static sl_whitelist_entry_t s_nvs_wl_buf[SL_WHITELIST_MAX_ITEMS];
static sl_used_otp_entry_t  s_nvs_otp_buf[SL_USED_OTP_MAX_ITEMS];
static sl_blacklist_entry_t s_nvs_bl_buf[SL_BLACKLIST_MAX_ITEMS];
static uint8_t              s_nvs_log_ring[SL_AUDIT_LOG_MAX_ITEMS][SL_LOG_RECORD_SIZE];

/* Constant-time byte comparison for NVS table scans */
static bool nvs_bytes_equal(const uint8_t *a, const uint8_t *b, size_t len)
{
    uint8_t diff = 0U;

    for (size_t i = 0U; i < len; ++i) {
        diff = (uint8_t)(diff | (uint8_t)(a[i] ^ b[i]));
    }
    return (diff == 0U);
}

/* Commit handle when prior ops succeeded, then close handle */
static sl_status_t nvs_commit_and_close(nvs_handle_t handle, bool ok)
{
    sl_status_t status = ok ? SL_OK : SL_ERR_STORAGE_IO;

    if (ok && (nvs_commit(handle) != ESP_OK)) {
        status = SL_ERR_STORAGE_IO;
    }
    nvs_close(handle);
    return status;
}

/* Load a variable-length struct array blob from an open NVS handle */
static sl_status_t nvs_load_array_blob(nvs_handle_t handle, const char *key,
                                       void *out_buf, size_t elem_size,
                                       uint16_t max_elems, uint16_t *out_count)
{
    size_t blob_len = 0U;
    esp_err_t err = nvs_get_blob(handle, key, NULL, &blob_len);

    if (err == ESP_ERR_NVS_NOT_FOUND) {
        *out_count = 0U;
        return SL_OK;
    }
    if (err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    if ((blob_len > ((size_t)max_elems * elem_size)) || ((blob_len % elem_size) != 0U)) {
        return SL_ERR_STORAGE_IO;
    }
    if (blob_len == 0U) {
        *out_count = 0U;
        return SL_OK;
    }
    if (nvs_get_blob(handle, key, out_buf, &blob_len) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    *out_count = (uint16_t)(blob_len / elem_size);
    return SL_OK;
}

/* Write or erase an array blob on an open handle and commit immediately */
static sl_status_t nvs_save_array_blob(nvs_handle_t handle, const char *key,
                                       const void *buf, size_t elem_size, uint16_t count)
{
    esp_err_t err = ESP_OK;

    if (count == 0U) {
        err = nvs_erase_key(handle, key);
        if ((err != ESP_OK) && (err != ESP_ERR_NVS_NOT_FOUND)) {
            return SL_ERR_STORAGE_IO;
        }
    } else if (nvs_set_blob(handle, key, buf, (size_t)count * elem_size) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    return (nvs_commit(handle) == ESP_OK) ? SL_OK : SL_ERR_STORAGE_IO;
}

/* Open NVS_NS_PIN read-only and load table array (returns count=0 when absent) */
static sl_status_t nvs_pin_table_load_ro(const char *key, void *buf, size_t elem_size,
                                         uint16_t max_elems, uint16_t *out_count)
{
    nvs_handle_t handle = 0U;
    const esp_err_t open_err = nvs_open(NVS_NS_PIN, NVS_READONLY, &handle);

    if (open_err == ESP_ERR_NVS_NOT_FOUND) {
        *out_count = 0U;
        return SL_OK;
    }
    if (open_err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    const sl_status_t st = nvs_load_array_blob(handle, key, buf, elem_size, max_elems, out_count);
    nvs_close(handle);
    return st;
}

/* Scan a PIN table stored in NVS_NS_PIN for matching 8B pin_hash at offset 0 */
static bool nvs_pin_table_contains(const char *key, void *buf, size_t elem_size,
                                   uint16_t max_elems, const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    uint16_t count = 0U;
    const uint8_t *rows = (const uint8_t *)buf;

    if (pin_hash == NULL) {
        return false;
    }
    if (nvs_pin_table_load_ro(key, buf, elem_size, max_elems, &count) != SL_OK) {
        return false;
    }
    for (uint16_t i = 0U; i < count; ++i) {
        if (nvs_bytes_equal(&rows[(size_t)i * elem_size], pin_hash, SL_PIN_HASH_SIZE)) {
            return true;
        }
    }
    return false;
}

/* Insert or update a row keyed by 8B pin_hash at offset 0 inside NVS_NS_PIN */
static sl_status_t nvs_pin_table_upsert(const char *key, void *buf, size_t elem_size,
                                        uint16_t max_elems, const void *entry)
{
    nvs_handle_t handle = 0U;
    uint16_t count = 0U;
    uint8_t *rows = (uint8_t *)buf;
    const uint8_t *src = (const uint8_t *)entry;
    bool updated = false;

    if (entry == NULL) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    sl_status_t status = nvs_load_array_blob(handle, key, buf, elem_size, max_elems, &count);
    if (status == SL_OK) {
        for (uint16_t i = 0U; i < count; ++i) {
            uint8_t *slot = &rows[(size_t)i * elem_size];
            if (nvs_bytes_equal(slot, src, SL_PIN_HASH_SIZE)) {
                (void)memcpy(slot, src, elem_size);
                updated = true;
                break;
            }
        }
        if (!updated) {
            if (count >= max_elems) {
                status = SL_ERR_STORAGE_FULL;
            } else {
                (void)memcpy(&rows[(size_t)count * elem_size], src, elem_size);
                count = (uint16_t)(count + 1U);
            }
        }
        if (status == SL_OK) {
            status = nvs_save_array_blob(handle, key, buf, elem_size, count);
        }
    }
    nvs_close(handle);
    return status;
}

/* Erase and commit all keys in one NVS namespace */
static sl_status_t nvs_erase_namespace(const char *ns_name)
{
    nvs_handle_t handle = 0U;
    const esp_err_t err = nvs_open(ns_name, NVS_READWRITE, &handle);

    if (err == ESP_ERR_NVS_NOT_FOUND) {
        return SL_OK;
    }
    if (err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    return nvs_commit_and_close(handle, nvs_erase_all(handle) == ESP_OK);
}

/* Load Audit Log header and ring entries from an open NVS_NS_LOG handle */
static sl_status_t nvs_load_log_state(nvs_handle_t handle, nvs_log_hdr_t *out_hdr)
{
    size_t hdr_len = sizeof(nvs_log_hdr_t);
    esp_err_t err = nvs_get_blob(handle, "hdr", out_hdr, &hdr_len);

    if (err == ESP_ERR_NVS_NOT_FOUND) {
        out_hdr->head = 0U;
        out_hdr->count = 0U;
        (void)memset(s_nvs_log_ring, 0, sizeof(s_nvs_log_ring));
        return SL_OK;
    }
    if ((err != ESP_OK) || (hdr_len != sizeof(nvs_log_hdr_t)) ||
        (out_hdr->count > (uint16_t)SL_AUDIT_LOG_MAX_ITEMS) ||
        (out_hdr->head >= (uint16_t)SL_AUDIT_LOG_MAX_ITEMS)) {
        return SL_ERR_STORAGE_IO;
    }
    if (out_hdr->count == 0U) {
        (void)memset(s_nvs_log_ring, 0, sizeof(s_nvs_log_ring));
        return SL_OK;
    }

    size_t ring_len = sizeof(s_nvs_log_ring);
    err = nvs_get_blob(handle, "ring", s_nvs_log_ring, &ring_len);
    return ((err == ESP_OK) && (ring_len == ((size_t)out_hdr->count * SL_LOG_RECORD_SIZE)))
               ? SL_OK
               : SL_ERR_STORAGE_IO;
}

/* Open NVS_NS_LOG read-only and load header + ring into static RAM buffer */
static sl_status_t nvs_open_log_ro(nvs_log_hdr_t *out_hdr)
{
    nvs_handle_t handle = 0U;
    const esp_err_t open_err = nvs_open(NVS_NS_LOG, NVS_READONLY, &handle);

    if (open_err == ESP_ERR_NVS_NOT_FOUND) {
        out_hdr->head = 0U;
        out_hdr->count = 0U;
        return SL_OK;
    }
    if (open_err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    const sl_status_t status = nvs_load_log_state(handle, out_hdr);
    nvs_close(handle);
    return status;
}

/* Initialize ESP-IDF NVS partition (or secure NVS when CONFIG_SL_NVS_ENCRYPTION is set) */
static sl_status_t nvs_storage_init(void)
{
    esp_err_t err = ESP_OK;

#ifdef CONFIG_SL_NVS_ENCRYPTION
    nvs_sec_cfg_t sec_cfg;
    const esp_partition_t *key_part =
        esp_partition_find_first(ESP_PARTITION_TYPE_DATA, ESP_PARTITION_SUBTYPE_DATA_NVS_KEYS, NULL);
    if (key_part == NULL) {
        err = ESP_ERR_NVS_PART_NOT_FOUND;
    } else {
        err = nvs_flash_read_security_cfg(key_part, &sec_cfg);
        if (err == ESP_OK) {
            err = nvs_flash_secure_init(&sec_cfg);
        }
        mbedtls_platform_zeroize(&sec_cfg, sizeof(sec_cfg));
    }
#else
    err = nvs_flash_init();
    if ((err == ESP_ERR_NVS_NO_FREE_PAGES) || (err == ESP_ERR_NVS_NEW_VERSION_FOUND)) {
        err = (nvs_flash_erase() == ESP_OK) ? nvs_flash_init() : ESP_FAIL;
    }
#endif

    return (err == ESP_OK) ? SL_OK : SL_ERR_STORAGE_IO;
}

static sl_status_t nvs_storage_save_master_seed(const uint8_t seed[SL_KEY_SIZE_32B],
                                                uint32_t device_id)
{
    nvs_handle_t handle = 0U;

    if (seed == NULL) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    const bool ok = (nvs_set_blob(handle, "seed", seed, SL_KEY_SIZE_32B) == ESP_OK) &&
                    (nvs_set_u32(handle, "dev_id", device_id) == ESP_OK);
    return nvs_commit_and_close(handle, ok);
}

static sl_status_t nvs_storage_load_master_seed(uint8_t out_seed[SL_KEY_SIZE_32B],
                                                uint32_t *out_device_id)
{
    nvs_handle_t handle = 0U;
    size_t len = SL_KEY_SIZE_32B;
    uint32_t dev_id = 0U;

    if ((out_seed == NULL) || (out_device_id == NULL)) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_SEC, NVS_READONLY, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    const bool ok = (nvs_get_blob(handle, "seed", out_seed, &len) == ESP_OK) &&
                    (len == SL_KEY_SIZE_32B) &&
                    (nvs_get_u32(handle, "dev_id", &dev_id) == ESP_OK);
    nvs_close(handle);
    if (ok) {
        *out_device_id = dev_id;
    }
    return ok ? SL_OK : SL_ERR_STORAGE_IO;
}

static sl_status_t nvs_storage_wipe_all_credentials(void)
{
    sl_status_t status = nvs_erase_namespace(NVS_NS_SEC);

    if (status == SL_OK) {
        status = nvs_erase_namespace(NVS_NS_PIN);
    }
    if (status == SL_OK) {
        status = nvs_erase_namespace(NVS_NS_LOG);
    }
    mbedtls_platform_zeroize(s_nvs_wl_buf, sizeof(s_nvs_wl_buf));
    mbedtls_platform_zeroize(s_nvs_otp_buf, sizeof(s_nvs_otp_buf));
    mbedtls_platform_zeroize(s_nvs_bl_buf, sizeof(s_nvs_bl_buf));
    mbedtls_platform_zeroize(s_nvs_log_ring, sizeof(s_nvs_log_ring));
    return status;
}

static sl_status_t nvs_storage_save_master_pin_hash(const uint8_t salt[SL_PBKDF2_SALT_SIZE],
                                                    const uint8_t hash[SL_PBKDF2_HASH_SIZE])
{
    nvs_handle_t handle = 0U;

    if ((salt == NULL) || (hash == NULL)) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    const bool ok = (nvs_set_blob(handle, "mpin_salt", salt, SL_PBKDF2_SALT_SIZE) == ESP_OK) &&
                    (nvs_set_blob(handle, "mpin_hash", hash, SL_PBKDF2_HASH_SIZE) == ESP_OK);
    return nvs_commit_and_close(handle, ok);
}

static sl_status_t nvs_storage_load_master_pin_hash(uint8_t out_salt[SL_PBKDF2_SALT_SIZE],
                                                    uint8_t out_hash[SL_PBKDF2_HASH_SIZE])
{
    nvs_handle_t handle = 0U;
    size_t salt_len = SL_PBKDF2_SALT_SIZE;
    size_t hash_len = SL_PBKDF2_HASH_SIZE;

    if ((out_salt == NULL) || (out_hash == NULL)) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_SEC, NVS_READONLY, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    const bool ok = (nvs_get_blob(handle, "mpin_salt", out_salt, &salt_len) == ESP_OK) &&
                    (salt_len == SL_PBKDF2_SALT_SIZE) &&
                    (nvs_get_blob(handle, "mpin_hash", out_hash, &hash_len) == ESP_OK) &&
                    (hash_len == SL_PBKDF2_HASH_SIZE);
    nvs_close(handle);
    return ok ? SL_OK : SL_ERR_STORAGE_IO;
}

static sl_status_t nvs_storage_save_rtc_state(uint32_t last_valid_utc, bool rtc_trusted)
{
    nvs_handle_t handle = 0U;
    const uint8_t trusted_u8 = rtc_trusted ? 1U : 0U;

    if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    const bool ok = (nvs_set_u32(handle, "rtc_utc", last_valid_utc) == ESP_OK) &&
                    (nvs_set_u8(handle, "rtc_trust", trusted_u8) == ESP_OK);
    return nvs_commit_and_close(handle, ok);
}

static sl_status_t nvs_storage_load_rtc_state(uint32_t *out_last_valid_utc,
                                              bool *out_rtc_trusted)
{
    nvs_handle_t handle = 0U;
    uint32_t utc_val = 0U;
    uint8_t trusted_u8 = 0U;

    if ((out_last_valid_utc == NULL) || (out_rtc_trusted == NULL)) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_SEC, NVS_READONLY, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    const bool ok = (nvs_get_u32(handle, "rtc_utc", &utc_val) == ESP_OK) &&
                    (nvs_get_u8(handle, "rtc_trust", &trusted_u8) == ESP_OK);
    nvs_close(handle);
    if (ok) {
        *out_last_valid_utc = utc_val;
        *out_rtc_trusted = (trusted_u8 != 0U);
    }
    return ok ? SL_OK : SL_ERR_STORAGE_IO;
}

static sl_status_t nvs_storage_save_anchor_chain_hash(const uint8_t anchor[SL_CHAIN_HASH_SIZE])
{
    nvs_handle_t handle = 0U;

    if (anchor == NULL) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_SEC, NVS_READWRITE, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }
    return nvs_commit_and_close(
        handle, nvs_set_blob(handle, "anchor", anchor, SL_CHAIN_HASH_SIZE) == ESP_OK);
}

static sl_status_t nvs_storage_load_anchor_chain_hash(uint8_t out_anchor[SL_CHAIN_HASH_SIZE])
{
    nvs_handle_t handle = 0U;
    size_t len = SL_CHAIN_HASH_SIZE;
    esp_err_t err = ESP_OK;

    if (out_anchor == NULL) {
        return SL_ERR_INVALID_ARG;
    }
    err = nvs_open(NVS_NS_SEC, NVS_READONLY, &handle);
    if (err == ESP_ERR_NVS_NOT_FOUND) {
        (void)memset(out_anchor, 0, SL_CHAIN_HASH_SIZE);
        return SL_OK;
    }
    if (err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    err = nvs_get_blob(handle, "anchor", out_anchor, &len);
    nvs_close(handle);
    if (err == ESP_ERR_NVS_NOT_FOUND) {
        (void)memset(out_anchor, 0, SL_CHAIN_HASH_SIZE);
        return SL_OK;
    }
    return ((err == ESP_OK) && (len == SL_CHAIN_HASH_SIZE)) ? SL_OK : SL_ERR_STORAGE_IO;
}

static sl_status_t nvs_storage_log_append(const uint8_t raw_record[SL_LOG_RECORD_SIZE])
{
    nvs_handle_t handle = 0U;
    nvs_log_hdr_t hdr = {0U, 0U};
    uint8_t evicted_anchor[SL_CHAIN_HASH_SIZE];
    bool anchor_updated = false;

    if (raw_record == NULL) {
        return SL_ERR_INVALID_ARG;
    }
    if (nvs_open(NVS_NS_LOG, NVS_READWRITE, &handle) != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    sl_status_t status = nvs_load_log_state(handle, &hdr);
    if (status == SL_OK) {
        if (hdr.count < (uint16_t)SL_AUDIT_LOG_MAX_ITEMS) {
            const size_t write_idx =
                ((size_t)hdr.head + (size_t)hdr.count) % SL_AUDIT_LOG_MAX_ITEMS;
            (void)memcpy(s_nvs_log_ring[write_idx], raw_record, SL_LOG_RECORD_SIZE);
            hdr.count = (uint16_t)(hdr.count + 1U);
        } else {
            (void)memcpy(evicted_anchor,
                         &s_nvs_log_ring[hdr.head][NVS_LOG_CHAIN_OFFSET],
                         SL_CHAIN_HASH_SIZE);
            (void)memcpy(s_nvs_log_ring[hdr.head], raw_record, SL_LOG_RECORD_SIZE);
            hdr.head = (uint16_t)(((size_t)hdr.head + 1U) % SL_AUDIT_LOG_MAX_ITEMS);
            anchor_updated = true;
        }
        const bool ok =
            (nvs_set_blob(handle, "ring", s_nvs_log_ring, (size_t)hdr.count * SL_LOG_RECORD_SIZE) == ESP_OK) &&
            (nvs_set_blob(handle, "hdr", &hdr, sizeof(hdr)) == ESP_OK);
        status = nvs_commit_and_close(handle, ok);
    } else {
        nvs_close(handle);
    }

    if ((status == SL_OK) && anchor_updated) {
        status = nvs_storage_save_anchor_chain_hash(evicted_anchor);
    }
    return status;
}

static sl_status_t nvs_storage_log_get_page(uint16_t start_idx, uint8_t max_count,
                                            uint8_t *out_records, uint8_t *out_count,
                                            bool *out_has_more)
{
    nvs_log_hdr_t hdr = {0U, 0U};

    if ((out_records == NULL) || (out_count == NULL) || (out_has_more == NULL) ||
        (max_count == 0U)) {
        return SL_ERR_INVALID_ARG;
    }

    const sl_status_t status = nvs_open_log_ro(&hdr);
    if (status != SL_OK) {
        return status;
    }
    if (start_idx >= hdr.count) {
        *out_count = 0U;
        *out_has_more = false;
        return SL_OK;
    }

    const uint8_t capped = (max_count > (uint8_t)SL_LOGS_PER_PAGE)
                               ? (uint8_t)SL_LOGS_PER_PAGE
                               : max_count;
    const size_t avail = (size_t)hdr.count - (size_t)start_idx;
    const uint8_t to_copy = (avail < (size_t)capped) ? (uint8_t)avail : capped;

    for (uint8_t i = 0U; i < to_copy; ++i) {
        const size_t ring_idx =
            ((size_t)hdr.head + (size_t)start_idx + (size_t)i) % SL_AUDIT_LOG_MAX_ITEMS;
        (void)memcpy(&out_records[(size_t)i * SL_LOG_RECORD_SIZE],
                     s_nvs_log_ring[ring_idx], SL_LOG_RECORD_SIZE);
    }
    *out_count = to_copy;
    *out_has_more = (((size_t)start_idx + (size_t)to_copy) < (size_t)hdr.count);
    return SL_OK;
}

static sl_status_t nvs_storage_log_get_last_chain_hash(uint8_t out_hash[SL_CHAIN_HASH_SIZE])
{
    nvs_log_hdr_t hdr = {0U, 0U};

    if (out_hash == NULL) {
        return SL_ERR_INVALID_ARG;
    }

    const sl_status_t status = nvs_open_log_ro(&hdr);
    if (status != SL_OK) {
        return status;
    }
    if (hdr.count == 0U) {
        (void)memset(out_hash, 0, SL_CHAIN_HASH_SIZE);
        return SL_OK;
    }

    const size_t last_idx =
        ((size_t)hdr.head + (size_t)hdr.count - 1U) % SL_AUDIT_LOG_MAX_ITEMS;
    (void)memcpy(out_hash, &s_nvs_log_ring[last_idx][NVS_LOG_CHAIN_OFFSET], SL_CHAIN_HASH_SIZE);
    return SL_OK;
}

static uint16_t nvs_storage_log_get_total_count(void)
{
    nvs_log_hdr_t hdr = {0U, 0U};
    nvs_handle_t handle = 0U;
    size_t hdr_len = sizeof(hdr);
    uint16_t total = 0U;

    if (nvs_open(NVS_NS_LOG, NVS_READONLY, &handle) == ESP_OK) {
        if ((nvs_get_blob(handle, "hdr", &hdr, &hdr_len) == ESP_OK) &&
            (hdr_len == sizeof(hdr)) && (hdr.count <= (uint16_t)SL_AUDIT_LOG_MAX_ITEMS)) {
            total = hdr.count;
        }
        nvs_close(handle);
    }
    return total;
}

static sl_status_t nvs_storage_wl_find(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                       sl_whitelist_entry_t *out_entry)
{
    uint16_t count = 0U;

    if ((pin_hash == NULL) || (out_entry == NULL)) {
        return SL_ERR_INVALID_ARG;
    }

    const sl_status_t status = nvs_pin_table_load_ro(
        "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t), SL_WHITELIST_MAX_ITEMS, &count);
    if (status != SL_OK) {
        return status;
    }
    for (uint16_t i = 0U; i < count; ++i) {
        if (nvs_bytes_equal(s_nvs_wl_buf[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE)) {
            *out_entry = s_nvs_wl_buf[i];
            return SL_OK;
        }
    }
    return SL_ERR_AUTH_FAIL;
}

static sl_status_t nvs_storage_wl_upsert(const sl_whitelist_entry_t *entry)
{
    return nvs_pin_table_upsert(
        "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t), SL_WHITELIST_MAX_ITEMS, entry);
}

static sl_status_t nvs_storage_wl_purge_expired(uint32_t now_hour_utc)
{
    nvs_handle_t handle = 0U;
    uint16_t count = 0U;
    const esp_err_t open_err = nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle);

    if (open_err == ESP_ERR_NVS_NOT_FOUND) {
        return SL_OK;
    }
    if (open_err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    sl_status_t status = nvs_load_array_blob(
        handle, "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t), SL_WHITELIST_MAX_ITEMS, &count);
    if (status == SL_OK) {
        uint16_t write_idx = 0U;
        for (uint16_t i = 0U; i < count; ++i) {
            const sl_whitelist_entry_t *cur = &s_nvs_wl_buf[i];
            const bool is_perm = (cur->pin_type == (uint8_t)SL_PIN_TYPE_PERMANENT) ||
                                 (cur->end_hour_utc == 0xFFFFFFFFU);
            if (is_perm || (cur->end_hour_utc > now_hour_utc)) {
                if (write_idx != i) {
                    s_nvs_wl_buf[write_idx] = *cur;
                }
                write_idx = (uint16_t)(write_idx + 1U);
            }
        }
        if (write_idx != count) {
            status = nvs_save_array_blob(
                handle, "wl", s_nvs_wl_buf, sizeof(sl_whitelist_entry_t), write_idx);
        }
    }
    nvs_close(handle);
    return status;
}

static bool nvs_storage_otp_is_used(const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    return nvs_pin_table_contains(
        "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t), SL_USED_OTP_MAX_ITEMS, pin_hash);
}

static sl_status_t nvs_storage_otp_mark_used(const sl_used_otp_entry_t *entry)
{
    return nvs_pin_table_upsert(
        "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t), SL_USED_OTP_MAX_ITEMS, entry);
}

static sl_status_t nvs_storage_otp_purge_expired(uint32_t now_hour_utc)
{
    nvs_handle_t handle = 0U;
    uint16_t count = 0U;
    const esp_err_t open_err = nvs_open(NVS_NS_PIN, NVS_READWRITE, &handle);

    if (open_err == ESP_ERR_NVS_NOT_FOUND) {
        return SL_OK;
    }
    if (open_err != ESP_OK) {
        return SL_ERR_STORAGE_IO;
    }

    sl_status_t status = nvs_load_array_blob(
        handle, "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t), SL_USED_OTP_MAX_ITEMS, &count);
    if (status == SL_OK) {
        uint16_t write_idx = 0U;
        for (uint16_t i = 0U; i < count; ++i) {
            if (s_nvs_otp_buf[i].expire_hour_utc > now_hour_utc) {
                if (write_idx != i) {
                    s_nvs_otp_buf[write_idx] = s_nvs_otp_buf[i];
                }
                write_idx = (uint16_t)(write_idx + 1U);
            }
        }
        if (write_idx != count) {
            status = nvs_save_array_blob(
                handle, "otp", s_nvs_otp_buf, sizeof(sl_used_otp_entry_t), write_idx);
        }
    }
    nvs_close(handle);
    return status;
}

static bool nvs_storage_bl_is_revoked(const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    return nvs_pin_table_contains(
        "bl", s_nvs_bl_buf, sizeof(sl_blacklist_entry_t), SL_BLACKLIST_MAX_ITEMS, pin_hash);
}

static sl_status_t nvs_storage_bl_add(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                      uint32_t expire_hour_utc)
{
    sl_blacklist_entry_t entry;

    if (pin_hash == NULL) {
        return SL_ERR_INVALID_ARG;
    }
    (void)memcpy(entry.pin_hash, pin_hash, SL_PIN_HASH_SIZE);
    entry.expire_hour_utc = expire_hour_utc;
    return nvs_pin_table_upsert(
        "bl", s_nvs_bl_buf, sizeof(sl_blacklist_entry_t), SL_BLACKLIST_MAX_ITEMS, &entry);
}

static const sl_storage_if_t sl_storage_nvs_if = {
    .init                    = nvs_storage_init,
    .save_master_seed        = nvs_storage_save_master_seed,
    .load_master_seed        = nvs_storage_load_master_seed,
    .wipe_all_credentials    = nvs_storage_wipe_all_credentials,
    .save_master_pin_hash    = nvs_storage_save_master_pin_hash,
    .load_master_pin_hash    = nvs_storage_load_master_pin_hash,
    .save_rtc_state          = nvs_storage_save_rtc_state,
    .load_rtc_state          = nvs_storage_load_rtc_state,
    .save_anchor_chain_hash  = nvs_storage_save_anchor_chain_hash,
    .load_anchor_chain_hash  = nvs_storage_load_anchor_chain_hash,
    .log_append              = nvs_storage_log_append,
    .log_get_page            = nvs_storage_log_get_page,
    .log_get_last_chain_hash = nvs_storage_log_get_last_chain_hash,
    .log_get_total_count     = nvs_storage_log_get_total_count,
    .wl_find                 = nvs_storage_wl_find,
    .wl_upsert               = nvs_storage_wl_upsert,
    .wl_purge_expired        = nvs_storage_wl_purge_expired,
    .otp_is_used             = nvs_storage_otp_is_used,
    .otp_mark_used           = nvs_storage_otp_mark_used,
    .otp_purge_expired       = nvs_storage_otp_purge_expired,
    .bl_is_revoked           = nvs_storage_bl_is_revoked,
    .bl_add                  = nvs_storage_bl_add
};

/**
 * @brief Return the default ESP-IDF NVS Flash storage implementation (`sl_storage_nvs.c`).
 *
 * @return Pointer to a static, immutable `sl_storage_if_t` instance.
 */
const sl_storage_if_t *sl_storage_esp_nvs_get(void)
{
    return &sl_storage_nvs_if;
}
