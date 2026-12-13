/**
 * @file sl_storage_mock.c
 * @brief Static RAM implementation of `sl_storage_if_t` for PC host unit tests.
 */

#include "sl_storage_mock.h"
#include <string.h>

/** @brief Byte offset of `chain_hash` inside a serialized 20-byte Audit Log record. */
#define MOCK_LOG_CHAIN_OFFSET (SL_LOG_RECORD_SIZE - SL_CHAIN_HASH_SIZE)

/**
 * @brief In-memory mirror of NVS namespaces `sl_sec`, `sl_pin`, and `sl_log`.
 */
typedef struct {
    bool                 initialized;
    bool                 inject_io_error;
    bool                 has_master_seed;
    uint8_t              master_seed[SL_KEY_SIZE_32B];
    uint32_t             device_id;
    bool                 has_master_pin;
    uint8_t              master_pin_salt[SL_PBKDF2_SALT_SIZE];
    uint8_t              master_pin_hash[SL_PBKDF2_HASH_SIZE];
    bool                 has_rtc_state;
    uint32_t             last_valid_utc;
    bool                 rtc_trusted;
    uint8_t              anchor_chain_hash[SL_CHAIN_HASH_SIZE];
    uint16_t             wl_count;
    sl_whitelist_entry_t wl[SL_WHITELIST_MAX_ITEMS];
    uint16_t             otp_count;
    sl_used_otp_entry_t  otp[SL_USED_OTP_MAX_ITEMS];
    uint16_t             bl_count;
    sl_blacklist_entry_t bl[SL_BLACKLIST_MAX_ITEMS];
    uint16_t             log_head;
    uint16_t             log_count;
    uint8_t              log_ring[SL_AUDIT_LOG_MAX_ITEMS][SL_LOG_RECORD_SIZE];
} sl_storage_mock_state_t;

static sl_storage_mock_state_t g_mock;

/**
 * @brief Constant-time-safe byte equality helper local to mock storage.
 *
 * @param[in] a    First byte slice.
 * @param[in] b    Second byte slice.
 * @param[in] len  Byte count to compare.
 *
 * @return `true` if all `len` bytes are identical, `false` otherwise.
 */
static bool mock_bytes_equal(const uint8_t *a, const uint8_t *b, size_t len)
{
    uint8_t diff = 0U;

    for (size_t i = 0U; i < len; ++i)
    {
        diff = (uint8_t)(diff | (uint8_t)(a[i] ^ b[i]));
    }

    return (diff == 0U);
}

/**
 * @brief Initialize the mock storage backend (`sl_storage_if_t::init`).
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` when error injection is active.
 */
static sl_status_t mock_init(void)
{
    sl_status_t status = SL_OK;

    if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        g_mock.initialized = true;
    }

    return status;
}

/**
 * @brief Store 32B `Master_Seed` and 32-bit `device_id` in RAM.
 */
static sl_status_t mock_save_master_seed(const uint8_t seed[SL_KEY_SIZE_32B], uint32_t device_id)
{
    sl_status_t status = SL_OK;

    if (seed == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        (void)memcpy(g_mock.master_seed, seed, SL_KEY_SIZE_32B);
        g_mock.device_id = device_id;
        g_mock.has_master_seed = true;
    }

    return status;
}

/**
 * @brief Load 32B `Master_Seed` and 32-bit `device_id` from RAM.
 */
static sl_status_t mock_load_master_seed(uint8_t out_seed[SL_KEY_SIZE_32B], uint32_t *out_device_id)
{
    sl_status_t status = SL_OK;

    if ((out_seed == NULL) || (out_device_id == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error || (!g_mock.has_master_seed))
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        (void)memcpy(out_seed, g_mock.master_seed, SL_KEY_SIZE_32B);
        *out_device_id = g_mock.device_id;
    }

    return status;
}

/**
 * @brief Erase all persisted secrets, PIN sets, RTC state, and Audit Logs in RAM.
 */
static sl_status_t mock_wipe_all_credentials(void)
{
    sl_status_t status = SL_OK;

    if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        const bool keep_init = g_mock.initialized;
        (void)memset(&g_mock, 0, sizeof(g_mock));
        g_mock.initialized = keep_init;
        g_mock.rtc_trusted = true;
    }

    return status;
}

/**
 * @brief Store Master PIN PBKDF2 salt (16B) and digest (32B) in RAM.
 */
static sl_status_t mock_save_master_pin_hash(const uint8_t salt[SL_PBKDF2_SALT_SIZE],
                                             const uint8_t hash[SL_PBKDF2_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if ((salt == NULL) || (hash == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        (void)memcpy(g_mock.master_pin_salt, salt, SL_PBKDF2_SALT_SIZE);
        (void)memcpy(g_mock.master_pin_hash, hash, SL_PBKDF2_HASH_SIZE);
        g_mock.has_master_pin = true;
    }

    return status;
}

/**
 * @brief Load Master PIN PBKDF2 salt (16B) and digest (32B) from RAM.
 */
static sl_status_t mock_load_master_pin_hash(uint8_t out_salt[SL_PBKDF2_SALT_SIZE],
                                             uint8_t out_hash[SL_PBKDF2_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if ((out_salt == NULL) || (out_hash == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error || (!g_mock.has_master_pin))
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        (void)memcpy(out_salt, g_mock.master_pin_salt, SL_PBKDF2_SALT_SIZE);
        (void)memcpy(out_hash, g_mock.master_pin_hash, SL_PBKDF2_HASH_SIZE);
    }

    return status;
}

/**
 * @brief Persist DS3231 anti-tamper watermark (`last_valid_utc`) and `rtc_trusted` flag.
 */
static sl_status_t mock_save_rtc_state(uint32_t last_valid_utc, bool rtc_trusted)
{
    sl_status_t status = SL_OK;

    if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        g_mock.last_valid_utc = last_valid_utc;
        g_mock.rtc_trusted = rtc_trusted;
        g_mock.has_rtc_state = true;
    }

    return status;
}

/**
 * @brief Load persisted DS3231 anti-tamper watermark and trust flag.
 */
static sl_status_t mock_load_rtc_state(uint32_t *out_last_valid_utc, bool *out_rtc_trusted)
{
    sl_status_t status = SL_OK;

    if ((out_last_valid_utc == NULL) || (out_rtc_trusted == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error || (!g_mock.has_rtc_state))
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        *out_last_valid_utc = g_mock.last_valid_utc;
        *out_rtc_trusted = g_mock.rtc_trusted;
    }

    return status;
}

/**
 * @brief Persist 8-byte Audit Log anchor chain hash.
 */
static sl_status_t mock_save_anchor_chain_hash(const uint8_t anchor[SL_CHAIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if (anchor == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        (void)memcpy(g_mock.anchor_chain_hash, anchor, SL_CHAIN_HASH_SIZE);
    }

    return status;
}

/**
 * @brief Load 8-byte Audit Log anchor chain hash (zeros prior to wrap-around).
 */
static sl_status_t mock_load_anchor_chain_hash(uint8_t out_anchor[SL_CHAIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if (out_anchor == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        (void)memcpy(out_anchor, g_mock.anchor_chain_hash, SL_CHAIN_HASH_SIZE);
    }

    return status;
}

/**
 * @brief Append a 20-byte Audit Log record to the 200-entry RAM ring buffer.
 */
static sl_status_t mock_log_append(const uint8_t raw_record[SL_LOG_RECORD_SIZE])
{
    sl_status_t status = SL_OK;

    if (raw_record == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        if (g_mock.log_count < (uint16_t)SL_AUDIT_LOG_MAX_ITEMS)
        {
            const size_t write_idx =
                ((size_t)g_mock.log_head + (size_t)g_mock.log_count) % SL_AUDIT_LOG_MAX_ITEMS;
            (void)memcpy(g_mock.log_ring[write_idx], raw_record, SL_LOG_RECORD_SIZE);
            g_mock.log_count = (uint16_t)(g_mock.log_count + 1U);
        }
        else
        {
            /* Ring buffer full: promote oldest overwritten record's chain_hash to anchor */
            (void)memcpy(g_mock.anchor_chain_hash,
                         &g_mock.log_ring[g_mock.log_head][MOCK_LOG_CHAIN_OFFSET],
                         SL_CHAIN_HASH_SIZE);
            (void)memcpy(g_mock.log_ring[g_mock.log_head], raw_record, SL_LOG_RECORD_SIZE);
            g_mock.log_head =
                (uint16_t)(((size_t)g_mock.log_head + 1U) % SL_AUDIT_LOG_MAX_ITEMS);
        }
    }

    return status;
}

/**
 * @brief Read a page of Audit Log records in chronological order from the RAM ring buffer.
 */
static sl_status_t mock_log_get_page(uint16_t start_idx,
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
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else if (start_idx >= g_mock.log_count)
    {
        *out_count = 0U;
        *out_has_more = false;
    }
    else
    {
        const uint8_t capped = (max_count > (uint8_t)SL_LOGS_PER_PAGE)
                                   ? (uint8_t)SL_LOGS_PER_PAGE
                                   : max_count;
        const size_t avail = (size_t)g_mock.log_count - (size_t)start_idx;
        const uint8_t to_copy = (avail < (size_t)capped) ? (uint8_t)avail : capped;

        for (uint8_t i = 0U; i < to_copy; ++i)
        {
            const size_t ring_idx =
                ((size_t)g_mock.log_head + (size_t)start_idx + (size_t)i) % SL_AUDIT_LOG_MAX_ITEMS;
            (void)memcpy(&out_records[(size_t)i * SL_LOG_RECORD_SIZE], g_mock.log_ring[ring_idx],
                         SL_LOG_RECORD_SIZE);
        }

        *out_count = to_copy;
        *out_has_more = (((size_t)start_idx + (size_t)to_copy) < (size_t)g_mock.log_count);
    }

    return status;
}

/**
 * @brief Retrieve the 8-byte `chain_hash` of the newest Audit Log record (zeros if empty).
 */
static sl_status_t mock_log_get_last_chain_hash(uint8_t out_hash[SL_CHAIN_HASH_SIZE])
{
    sl_status_t status = SL_OK;

    if (out_hash == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else if (g_mock.log_count == 0U)
    {
        (void)memset(out_hash, 0, SL_CHAIN_HASH_SIZE);
    }
    else
    {
        const size_t last_idx =
            ((size_t)g_mock.log_head + (size_t)g_mock.log_count - 1U) % SL_AUDIT_LOG_MAX_ITEMS;
        (void)memcpy(out_hash, &g_mock.log_ring[last_idx][MOCK_LOG_CHAIN_OFFSET],
                     SL_CHAIN_HASH_SIZE);
    }

    return status;
}

/**
 * @brief Return the number of Audit Log records currently held in RAM.
 */
static uint16_t mock_log_get_total_count(void)
{
    return g_mock.log_count;
}

/**
 * @brief Look up an entry in Active Whitelist W by its 8-byte PIN hash.
 */
static sl_status_t mock_wl_find(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                sl_whitelist_entry_t *out_entry)
{
    sl_status_t status = SL_ERR_AUTH_FAIL;

    if ((pin_hash == NULL) || (out_entry == NULL))
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        for (uint16_t i = 0U; i < g_mock.wl_count; ++i)
        {
            if (mock_bytes_equal(g_mock.wl[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
            {
                *out_entry = g_mock.wl[i];
                status = SL_OK;
                break;
            }
        }
    }

    return status;
}

/**
 * @brief Insert or update an entry in Active Whitelist W (max 199 entries).
 */
static sl_status_t mock_wl_upsert(const sl_whitelist_entry_t *entry)
{
    sl_status_t status = SL_OK;

    if (entry == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        bool updated = false;

        for (uint16_t i = 0U; i < g_mock.wl_count; ++i)
        {
            if (mock_bytes_equal(g_mock.wl[i].pin_hash, entry->pin_hash, SL_PIN_HASH_SIZE))
            {
                g_mock.wl[i] = *entry;
                updated = true;
                break;
            }
        }

        if (!updated)
        {
            if (g_mock.wl_count >= (uint16_t)SL_WHITELIST_MAX_ITEMS)
            {
                status = SL_ERR_STORAGE_FULL;
            }
            else
            {
                g_mock.wl[g_mock.wl_count] = *entry;
                g_mock.wl_count = (uint16_t)(g_mock.wl_count + 1U);
            }
        }
    }

    return status;
}

/**
 * @brief Purge expired Duration entries (`end_hour_utc <= now_hour_utc`) from Whitelist W.
 */
static sl_status_t mock_wl_purge_expired(uint32_t now_hour_utc)
{
    sl_status_t status = SL_OK;

    if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        uint16_t write_idx = 0U;

        for (uint16_t i = 0U; i < g_mock.wl_count; ++i)
        {
            const sl_whitelist_entry_t *cur = &g_mock.wl[i];
            const bool is_permanent = (cur->pin_type == (uint8_t)SL_PIN_TYPE_PERMANENT) ||
                                      (cur->end_hour_utc == 0xFFFFFFFFU);
            const bool keep = is_permanent || (cur->end_hour_utc > now_hour_utc);

            if (keep)
            {
                if (write_idx != i)
                {
                    g_mock.wl[write_idx] = *cur;
                }
                write_idx = (uint16_t)(write_idx + 1U);
            }
        }
        g_mock.wl_count = write_idx;
    }

    return status;
}

/**
 * @brief Check whether a One-time PIN hash is already present in Used Set U.
 */
static bool mock_otp_is_used(const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    bool found = false;

    if ((pin_hash != NULL) && (!g_mock.inject_io_error))
    {
        for (uint16_t i = 0U; i < g_mock.otp_count; ++i)
        {
            if (mock_bytes_equal(g_mock.otp[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
            {
                found = true;
                break;
            }
        }
    }

    return found;
}

/**
 * @brief Mark a One-time PIN hash as used in Used Set U (max 32 entries).
 */
static sl_status_t mock_otp_mark_used(const sl_used_otp_entry_t *entry)
{
    sl_status_t status = SL_OK;

    if (entry == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        bool exists = false;

        for (uint16_t i = 0U; i < g_mock.otp_count; ++i)
        {
            if (mock_bytes_equal(g_mock.otp[i].pin_hash, entry->pin_hash, SL_PIN_HASH_SIZE))
            {
                g_mock.otp[i] = *entry;
                exists = true;
                break;
            }
        }

        if (!exists)
        {
            if (g_mock.otp_count >= (uint16_t)SL_USED_OTP_MAX_ITEMS)
            {
                status = SL_ERR_STORAGE_FULL;
            }
            else
            {
                g_mock.otp[g_mock.otp_count] = *entry;
                g_mock.otp_count = (uint16_t)(g_mock.otp_count + 1U);
            }
        }
    }

    return status;
}

/**
 * @brief Purge expired entries (`expire_hour_utc <= now_hour_utc`) from Used Set U.
 */
static sl_status_t mock_otp_purge_expired(uint32_t now_hour_utc)
{
    sl_status_t status = SL_OK;

    if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        uint16_t write_idx = 0U;

        for (uint16_t i = 0U; i < g_mock.otp_count; ++i)
        {
            if (g_mock.otp[i].expire_hour_utc > now_hour_utc)
            {
                if (write_idx != i)
                {
                    g_mock.otp[write_idx] = g_mock.otp[i];
                }
                write_idx = (uint16_t)(write_idx + 1U);
            }
        }
        g_mock.otp_count = write_idx;
    }

    return status;
}

/**
 * @brief Check whether an Offline PIN hash is present in Blacklist B.
 */
static bool mock_bl_is_revoked(const uint8_t pin_hash[SL_PIN_HASH_SIZE])
{
    bool revoked = false;

    if ((pin_hash != NULL) && (!g_mock.inject_io_error))
    {
        for (uint16_t i = 0U; i < g_mock.bl_count; ++i)
        {
            if (mock_bytes_equal(g_mock.bl[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
            {
                revoked = true;
                break;
            }
        }
    }

    return revoked;
}

/**
 * @brief Add or update an Offline PIN hash in Blacklist B (max 32 entries).
 */
static sl_status_t mock_bl_add(const uint8_t pin_hash[SL_PIN_HASH_SIZE], uint32_t expire_hour_utc)
{
    sl_status_t status = SL_OK;

    if (pin_hash == NULL)
    {
        status = SL_ERR_INVALID_ARG;
    }
    else if (g_mock.inject_io_error)
    {
        status = SL_ERR_STORAGE_IO;
    }
    else
    {
        bool updated = false;

        for (uint16_t i = 0U; i < g_mock.bl_count; ++i)
        {
            if (mock_bytes_equal(g_mock.bl[i].pin_hash, pin_hash, SL_PIN_HASH_SIZE))
            {
                g_mock.bl[i].expire_hour_utc = expire_hour_utc;
                updated = true;
                break;
            }
        }

        if (!updated)
        {
            if (g_mock.bl_count >= (uint16_t)SL_BLACKLIST_MAX_ITEMS)
            {
                status = SL_ERR_STORAGE_FULL;
            }
            else
            {
                (void)memcpy(g_mock.bl[g_mock.bl_count].pin_hash, pin_hash, SL_PIN_HASH_SIZE);
                g_mock.bl[g_mock.bl_count].expire_hour_utc = expire_hour_utc;
                g_mock.bl_count = (uint16_t)(g_mock.bl_count + 1U);
            }
        }
    }

    return status;
}

static const sl_storage_if_t s_sl_storage_mock_if = {
    .init = mock_init,
    .save_master_seed = mock_save_master_seed,
    .load_master_seed = mock_load_master_seed,
    .wipe_all_credentials = mock_wipe_all_credentials,
    .save_master_pin_hash = mock_save_master_pin_hash,
    .load_master_pin_hash = mock_load_master_pin_hash,
    .save_rtc_state = mock_save_rtc_state,
    .load_rtc_state = mock_load_rtc_state,
    .save_anchor_chain_hash = mock_save_anchor_chain_hash,
    .load_anchor_chain_hash = mock_load_anchor_chain_hash,
    .log_append = mock_log_append,
    .log_get_page = mock_log_get_page,
    .log_get_last_chain_hash = mock_log_get_last_chain_hash,
    .log_get_total_count = mock_log_get_total_count,
    .wl_find = mock_wl_find,
    .wl_upsert = mock_wl_upsert,
    .wl_purge_expired = mock_wl_purge_expired,
    .otp_is_used = mock_otp_is_used,
    .otp_mark_used = mock_otp_mark_used,
    .otp_purge_expired = mock_otp_purge_expired,
    .bl_is_revoked = mock_bl_is_revoked,
    .bl_add = mock_bl_add,
};

/**
 * @brief Return pointer to the singleton RAM mock `sl_storage_if_t` instance.
 *
 * @return Immutable pointer to static `sl_storage_if_t` vtable backed by RAM.
 */
const sl_storage_if_t *sl_storage_mock_get(void)
{
    return &s_sl_storage_mock_if;
}

/**
 * @brief Reset all mock RAM state (secrets, PIN sets, logs, error injection) to factory defaults.
 */
void sl_storage_mock_reset(void)
{
    (void)memset(&g_mock, 0, sizeof(g_mock));
    g_mock.rtc_trusted = true;
}

/**
 * @brief Enable or disable simulated `SL_ERR_STORAGE_IO` failures across storage calls.
 *
 * @param[in] enable  `true` to force I/O failures; `false` for normal operation.
 */
void sl_storage_mock_set_io_error(bool enable)
{
    g_mock.inject_io_error = enable;
}
