/**
 * @file sl_storage.h
 * @brief Storage abstraction interface separating security logic from NVS Flash / Host RAM.
 *
 * @note Defines the `sl_storage_if_t` vtable so all `sl_offline_pin` and `sl_ble_proto`
 *       logic compiles identically against Host RAM (`sl_storage_mock.c`) and ESP32
 *       NVS Flash (`sl_storage_nvs.c`). Plaintext PINs are never stored; only 8B hashes.
 */

#ifndef SL_STORAGE_H
#define SL_STORAGE_H

#include "sl_types.h"

/**
 * @brief Active Whitelist W entry (16 bytes aligned) for activated Duration/Permanent PINs.
 */
typedef struct {
    uint8_t  pin_hash[SL_PIN_HASH_SIZE]; /**< SHA-256(K_PIN || uint32_BE(C))[0..7]. */
    uint32_t end_hour_utc;               /**< Expiry UTC hour, or 0xFFFFFFFFU for Permanent. */
    uint8_t  pin_type;                   /**< Policy type from `sl_pin_type_t`. */
    uint8_t  reserved[3];                /**< Zero padding for 16-byte record alignment. */
} sl_whitelist_entry_t;

/**
 * @brief Used One-time Set U entry (12 bytes) preventing 24h replay of One-time PINs.
 */
typedef struct {
    uint8_t  pin_hash[SL_PIN_HASH_SIZE]; /**< SHA-256(K_PIN || uint32_BE(C))[0..7]. */
    uint32_t expire_hour_utc;            /**< Purge deadline (StartHour + 24). */
} sl_used_otp_entry_t;

/**
 * @brief Blacklist B entry (12 bytes) storing owner-revoked Offline PINs.
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Step 3 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Step 3 */
typedef struct {
    uint8_t  pin_hash[SL_PIN_HASH_SIZE]; /**< SHA-256(K_PIN || uint32_BE(C))[0..7]. */
    uint32_t expire_hour_utc;            /**< Purge deadline (or 0xFFFFFFFFU for Permanent). */
} sl_blacklist_entry_t;

/**
 * @brief Virtual table of non-volatile storage operations for credentials, PIN sets, and logs.
 */
typedef struct {
    /**
     * @brief Initialize the storage backend (`nvs_flash_init()` or RAM mock).
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on initialization failure.
     */
    sl_status_t (*init)(void);

    /**
     * @brief Persist the 32-byte `Master_Seed` and 32-bit `device_id` to non-volatile storage.
     * @param[in] seed       32-byte Master_Seed buffer.
     * @param[in] device_id  32-bit lock identifier.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*save_master_seed)(const uint8_t seed[SL_KEY_SIZE_32B], uint32_t device_id);

    /**
     * @brief Load the persisted `Master_Seed` and `device_id`.
     * @param[out] out_seed       32-byte output buffer receiving `Master_Seed`.
     * @param[out] out_device_id  Pointer receiving the stored 32-bit `device_id`.
     * @return `SL_OK` if provisioned and loaded; `SL_ERR_STORAGE_IO` if unprovisioned or error.
     */
    sl_status_t (*load_master_seed)(uint8_t out_seed[SL_KEY_SIZE_32B], uint32_t *out_device_id);

    /**
     * @brief Erase all persisted secrets, PIN lists, RTC state, and logs (`CMD_UNPAIR`).
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*wipe_all_credentials)(void);

    /**
     * @brief Persist the Master PIN PBKDF2 salt (16B) and hash (32B).
     * @param[in] salt  16-byte PBKDF2 random salt.
     * @param[in] hash  32-byte PBKDF2-HMAC-SHA256 output digest.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*save_master_pin_hash)(const uint8_t salt[SL_PBKDF2_SALT_SIZE],
                                        const uint8_t hash[SL_PBKDF2_HASH_SIZE]);

    /**
     * @brief Load the Master PIN PBKDF2 salt (16B) and hash (32B).
     * @param[out] out_salt  16-byte buffer receiving the stored salt.
     * @param[out] out_hash  32-byte buffer receiving the stored PBKDF2 digest.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` if not set or read failure.
     */
    sl_status_t (*load_master_pin_hash)(uint8_t out_salt[SL_PBKDF2_SALT_SIZE],
                                        uint8_t out_hash[SL_PBKDF2_HASH_SIZE]);

    /**
     * @brief Persist DS3231 anti-tamper watermark (`last_valid_utc`) and `rtc_trusted` flag.
     * @param[in] last_valid_utc  Monotonic Unix UTC timestamp watermark (seconds).
     * @param[in] rtc_trusted     `true` if RTC is trusted; `false` if tamper detected.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*save_rtc_state)(uint32_t last_valid_utc, bool rtc_trusted);

    /**
     * @brief Load persisted DS3231 anti-tamper watermark and trust flag.
     * @param[out] out_last_valid_utc  Pointer receiving last valid UTC timestamp (seconds).
     * @param[out] out_rtc_trusted     Pointer receiving current trust status.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*load_rtc_state)(uint32_t *out_last_valid_utc, bool *out_rtc_trusted);

    /**
     * @brief Save the 8-byte anchor chain hash of the oldest overwritten Audit Log entry.
     * @param[in] anchor  8-byte `chain_hash` anchor for ring buffer wrap-around continuity.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*save_anchor_chain_hash)(const uint8_t anchor[SL_CHAIN_HASH_SIZE]);

    /**
     * @brief Load the 8-byte Audit Log anchor chain hash (zeros before first wrap-around).
     * @param[out] out_anchor  8-byte buffer receiving the anchor chain hash.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*load_anchor_chain_hash)(uint8_t out_anchor[SL_CHAIN_HASH_SIZE]);

    /**
     * @brief Append a serialized 20-byte hash-chained Audit Log record to the 200-entry ring buffer.
     * @param[in] raw_record  20-byte Little-Endian Audit Log record including 8B `chain_hash`.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*log_append)(const uint8_t raw_record[SL_LOG_RECORD_SIZE]);

    /**
     * @brief Read up to `max_count` Audit Log records starting at logical index `start_idx`.
     * @param[in]  start_idx     0-based logical record index in chronological order.
     * @param[in]  max_count     Maximum number of 20B records to copy (capped at `SL_LOGS_PER_PAGE`).
     * @param[out] out_records   Caller buffer of size >= `max_count * SL_LOG_RECORD_SIZE`.
     * @param[out] out_count     Actual number of records written to `out_records`.
     * @param[out] out_has_more  `true` if additional records exist beyond this page.
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*log_get_page)(uint16_t start_idx,
                                uint8_t max_count,
                                uint8_t *out_records,
                                uint8_t *out_count,
                                bool *out_has_more);

    /**
     * @brief Retrieve the 8-byte `chain_hash` of the most recently appended Audit Log record.
     * @param[out] out_hash  8-byte output buffer (all zeros if log is empty).
     * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*log_get_last_chain_hash)(uint8_t out_hash[SL_CHAIN_HASH_SIZE]);

    /**
     * @brief Return the total number of Audit Log records currently available in the ring buffer.
     * @return Count in range `[0, SL_AUDIT_LOG_MAX_ITEMS]`.
     */
    uint16_t    (*log_get_total_count)(void);

    /**
     * @brief Look up an entry in Active Whitelist W by its 8-byte PIN hash.
     * @param[in]  pin_hash   8-byte PIN hash to search for.
     * @param[out] out_entry  Matching `sl_whitelist_entry_t` if found.
     * @return `SL_OK` if found; `SL_ERR_AUTH_FAIL` if absent; `SL_ERR_INVALID_ARG` on NULL.
     */
    sl_status_t (*wl_find)(const uint8_t pin_hash[SL_PIN_HASH_SIZE], sl_whitelist_entry_t *out_entry);

    /**
     * @brief Insert or update an entry in Active Whitelist W (max 199 entries).
     * @param[in] entry  Pointer to `sl_whitelist_entry_t` to insert or update.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_FULL` if 199 slots are occupied;
     *         `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*wl_upsert)(const sl_whitelist_entry_t *entry);

    /**
     * @brief Remove expired Duration entries (`end_hour_utc <= now_hour_utc`) from Whitelist W.
     * @param[in] now_hour_utc  Current UTC hour (`floor(now_utc_sec / 3600)`).
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*wl_purge_expired)(uint32_t now_hour_utc);

    /**
     * @brief Check whether a One-time PIN hash is already recorded in Used Set U.
     * @param[in] pin_hash  8-byte PIN hash to query.
     * @return `true` if already used (replay); `false` otherwise.
     */
    bool        (*otp_is_used)(const uint8_t pin_hash[SL_PIN_HASH_SIZE]);

    /**
     * @brief Record a consumed One-time PIN in Used Set U (max 32 entries).
     * @param[in] entry  Pointer to `sl_used_otp_entry_t` (`pin_hash` and `expire_hour_utc`).
     * @return `SL_OK` on success; `SL_ERR_STORAGE_FULL`, `SL_ERR_INVALID_ARG`, or `SL_ERR_STORAGE_IO`.
     */
    sl_status_t (*otp_mark_used)(const sl_used_otp_entry_t *entry);

    /**
     * @brief Remove expired entries (`expire_hour_utc <= now_hour_utc`) from Used Set U.
     * @param[in] now_hour_utc  Current UTC hour.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on error.
     */
    sl_status_t (*otp_purge_expired)(uint32_t now_hour_utc);

    /**
     * @brief Check whether an Offline PIN hash has been revoked in Blacklist B.
     * @param[in] pin_hash  8-byte PIN hash to query.
     * @return `true` if blacklisted; `false` otherwise.
     */
    bool        (*bl_is_revoked)(const uint8_t pin_hash[SL_PIN_HASH_SIZE]);

    /**
     * @brief Add an Offline PIN hash to Blacklist B (max 32 entries).
     * @param[in] pin_hash         8-byte hash of the revoked PIN.
     * @param[in] expire_hour_utc  Expiry UTC hour after which the blacklist entry may be pruned.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_FULL`, `SL_ERR_INVALID_ARG`, or `SL_ERR_STORAGE_IO`.
     */
    sl_status_t (*bl_add)(const uint8_t pin_hash[SL_PIN_HASH_SIZE], uint32_t expire_hour_utc);
} sl_storage_if_t;

/**
 * @brief Return the default ESP-IDF NVS Flash storage implementation (`sl_storage_nvs.c`).
 *
 * @return Pointer to a static, immutable `sl_storage_if_t` instance.
 */
const sl_storage_if_t *sl_storage_esp_nvs_get(void);

#endif /* SL_STORAGE_H */
