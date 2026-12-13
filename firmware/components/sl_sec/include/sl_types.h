/**
 * @file sl_types.h
 * @brief Shared error codes, frozen protocol constants, and core data types for `sl_sec`.
 *
 * @note Endianness contract:
 *       - Little-Endian: BLE binary payloads, GATT fields, and 20B Audit Log records.
 *       - Big-Endian: HKDF-SHA256 salt, Feistel tweak, AuthTag, and round-F inputs.
 * @note MISRA-C:2012 compliance: fixed-width integer types only, unsigned `U` suffixes
 *       on unsigned constants, no dynamic memory allocation.
 */

#ifndef SL_TYPES_H
#define SL_TYPES_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/** @brief Semantic version numbers of the `sl_sec` component. */
#define SL_SEC_VERSION_MAJOR    1U
#define SL_SEC_VERSION_MINOR    0U
#define SL_SEC_VERSION_PATCH    0U

/** @brief Cryptographic key, nonce, IV, and authentication tag sizes (bytes). */
#define SL_KEY_SIZE_16B         16U
#define SL_KEY_SIZE_32B         32U
#define SL_NONCE_SIZE           16U
#define SL_IV_SIZE              16U
#define SL_MAC_TAG_SIZE         16U

/** @brief Offline Time-PIN, Master PIN, and Audit Log field sizes (bytes/digits). */
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 4-5 */
#define SL_PIN_HASH_SIZE        8U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 4 */
#define SL_PIN_DIGITS_LEN       9U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 4-5 */
#define SL_MASTER_PIN_LEN       6U
#define SL_PBKDF2_SALT_SIZE     16U
#define SL_PBKDF2_HASH_SIZE     32U
/** @brief PBKDF2-HMAC-SHA256 iteration count for 6-digit Master PIN hashing. */
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 2-5 */
#define SL_PBKDF2_ITERATIONS    10000U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_CHAIN_HASH_SIZE      8U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_PIN_SHORT_ID_SIZE    4U

/** @brief NVS capacity limits, Audit Log framing bounds, RTC bounds, and Cycle-Walking cap. */
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_WHITELIST_MAX_ITEMS      199U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_USED_OTP_MAX_ITEMS       32U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_BLACKLIST_MAX_ITEMS      32U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_AUDIT_LOG_MAX_ITEMS      200U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_LOG_RECORD_SIZE          20U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 3-5 */
#define SL_LOGS_PER_PAGE            6U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 4 */
#define SL_MAX_CYCLE_WALK_STEPS     64U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Steps 4-5 */
#define SL_RTC_MIN_VALID_UTC        1767225600U /**< 2026-01-01 00:00:00 UTC epoch floor. */
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 4 */
#define SL_RTC_MAX_FUTURE_JUMP_SEC  31536000U   /**< 365 days max untrusted RTC jump. */

/** @brief Frozen BLE v1.0 framing constants, bitmasks, and command magic values. */
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_PROTO_VERSION          0x01U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_PROVISION_CONFIRM_MAGIC 0x4F4B3031U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_UNPAIR_MAGIC           0x554E5052U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_FLAG_ENCRYPTED         0x01U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_FLAG_IS_RESPONSE       0x02U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_FLAG_HAS_MORE          0x04U
/* cppcheck-suppress misra-c2012-2.5 ; public API constant used in Step 5 */
#define SL_BLE_FLAG_VALID_MASK        0x07U

/**
 * @brief Status and error codes returned by all `sl_sec` module APIs.
 */
typedef enum {
    SL_OK = 0,                      /**< Operation succeeded. */
    SL_ERR_INVALID_ARG      = -1,   /**< NULL pointer, invalid length, or out-of-range input. */
    SL_ERR_CRYPTO_FAIL      = -2,   /**< Underlying mbedTLS/TRNG failure or Cycle-Walking cap reached. */
    SL_ERR_AUTH_FAIL        = -3,   /**< Invalid HMAC Tag, PKCS#7 padding, or PIN AuthTag. */
    SL_ERR_REPLAY_DETECTED  = -4,   /**< Replayed BLE Nonce or previously used One-time PIN. */
    SL_ERR_PIN_EXPIRED      = -5,   /**< Offline PIN expired or entered past duration (delta >= d). */
    SL_ERR_PIN_BLACKLISTED  = -6,   /**< Offline PIN revoked by owner via BLE. */
    SL_ERR_LOCKED_OUT       = -7,   /**< Keypad temporarily locked out after consecutive failures. */
    SL_ERR_STORAGE_FULL     = -8,   /**< Storage table full (e.g., Whitelist W at 199 entries). */
    SL_ERR_STORAGE_IO       = -9,   /**< NVS Flash read/write/commit I/O error. */
    SL_ERR_BUFFER_TOO_SMALL = -10,  /**< Caller-provided output buffer is smaller than required. */
    SL_ERR_RTC_TAMPER       = -11,  /**< DS3231 rollback, jump > 365 days, OSF=1, or I2C failure. */
    SL_ERR_CHUNK_INCOMPLETE = 1     /**< Fallback chunking awaiting remaining fragments. */
} sl_status_t;

/**
 * @brief Offline Time-PIN policy categories encoded in 2 bits of the 30-bit plaintext.
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Steps 3-5 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Steps 3-5 */
typedef enum {
    SL_PIN_TYPE_DURATION  = 0x00,   /**< Multi-use during [T, T + duration_hours). */
    SL_PIN_TYPE_ONETIME   = 0x01,   /**< Single-use within 24h activation window. */
    SL_PIN_TYPE_PERMANENT = 0x02    /**< Activate within 24h, valid permanently thereafter. */
} sl_pin_type_t;

/**
 * @brief BLE v1.0 application-layer command opcodes (App to Lock).
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Steps 3-5 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Steps 3-5 */
typedef enum {
    SL_CMD_PROVISION_INIT    = 0x01, /**< Initiate pairing; lock returns HW TRNG seed. */
    SL_CMD_PROVISION_CONFIRM = 0x02, /**< Proof-of-possession confirming App received Master_Seed. */
    SL_CMD_HELLO             = 0x10, /**< Request fresh 16-byte session Nonce and lock status. */
    SL_CMD_UNLOCK            = 0x20, /**< Authenticated unlock command from Owner App. */
    SL_CMD_SYNC_TIME         = 0x21, /**< Sync UTC epoch to DS3231 and restore `rtc_trusted`. */
    SL_CMD_GET_LOGS          = 0x22, /**< Pull paginated Audit Log records (up to 6 per page). */
    SL_CMD_CHANGE_MASTER_PIN = 0x23, /**< Update fixed 6-digit Master PIN (PBKDF2). */
    SL_CMD_BLACKLIST_PIN     = 0x24, /**< Revoke an Offline PIN early using its 8B hash. */
    SL_CMD_UNPAIR            = 0x30  /**< Authenticated unpair; wipes keys and BLE bonds. */
} sl_cmd_id_t;

/**
 * @brief BLE v1.0 application-layer response opcodes (Lock to App).
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Step 5 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Step 5 */
typedef enum {
    SL_RESP_OK             = 0x80, /**< Command acknowledgment (`ref_opcode || status || data`). */
    SL_RESP_PROVISION_SEED = 0x81, /**< Hardware TRNG Master_Seed + confirm_nonce + device_id. */
    SL_RESP_NONCE          = 0x90, /**< 26B session challenge (`nonce || state || rtc || anchor`). */
    SL_RESP_LOGS_PAGE      = 0xA2, /**< Paginated 20B hash-chained Audit Log response. */
    SL_RESP_ERR            = 0xFF  /**< Protocol/authentication error (`ref_opcode || err_code`). */
} sl_resp_id_t;

/**
 * @brief BLE protocol error codes carried inside `SL_RESP_ERR` payloads.
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Step 5 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Step 5 */
typedef enum {
    SL_BLE_ERR_INVALID_FRAME  = 0x01, /**< Bad version, length, flags, or unencrypted command. */
    SL_BLE_ERR_NONCE_INVALID  = 0x02, /**< Missing, expired, or already-consumed Nonce. */
    SL_BLE_ERR_HMAC_FAILED    = 0x03, /**< HMAC-SHA256 verification mismatch. */
    SL_BLE_ERR_DECRYPT_FAILED = 0x04, /**< AES-128-CBC / PKCS#7 unpadding failure. */
    SL_BLE_ERR_INVALID_STATE  = 0x05, /**< Command disallowed in current lock lifecycle state. */
    SL_BLE_ERR_STORAGE_FAIL   = 0x06, /**< NVS Flash or DS3231 RTC storage failure. */
    SL_BLE_ERR_MOTOR_JAM      = 0x07, /**< Physical lock actuator failure during unlock. */
    SL_BLE_ERR_RATE_LIMITED   = 0x08  /**< >= 3 consecutive BLE authentication failures. */
} sl_ble_err_t;

/**
 * @brief Audit Log event identifiers recorded in the 20-byte hash-chained ring buffer.
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Steps 3-5 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Steps 3-5 */
typedef enum {
    SL_LOG_EVT_BLE_UNLOCK          = 0x01, /**< Door unlocked via authenticated Owner BLE. */
    SL_LOG_EVT_PIN_UNLOCK          = 0x02, /**< Door unlocked via valid Offline Time-PIN. */
    SL_LOG_EVT_MASTER_PIN_UNLOCK   = 0x03, /**< Door unlocked via 6-digit Master PIN. */
    SL_LOG_EVT_PIN_FAIL            = 0x04, /**< Invalid PIN entry attempt recorded. */
    SL_LOG_EVT_LOCKOUT_TRIGGERED   = 0x05, /**< Progressive keypad lockout (60s/300s) triggered. */
    SL_LOG_EVT_BLE_REPLAY_REJECTED = 0x06, /**< Replayed BLE Nonce rejected by protocol layer. */
    SL_LOG_EVT_PIN_REVOKED         = 0x07, /**< Offline PIN added to Blacklist B via BLE. */
    SL_LOG_EVT_RTC_TAMPER          = 0x08, /**< DS3231 RTC tamper condition detected. */
    SL_LOG_EVT_DOOR_FORCED_OPEN    = 0x09  /**< Reed switch detected forced door opening. */
} sl_log_event_t;

/**
 * @brief Derived cryptographic key triple produced via HKDF-SHA256 from Master_Seed.
 */
typedef struct {
    uint8_t k_enc[SL_KEY_SIZE_16B]; /**< AES-128-CBC encryption key for BLE App Layer (16B). */
    uint8_t k_mac[SL_KEY_SIZE_32B]; /**< HMAC-SHA256 authentication key for BLE App Layer (32B). */
    uint8_t k_pin[SL_KEY_SIZE_32B]; /**< Root key for Offline Time-PIN Feistel & PinHash_8B (32B). */
} sl_keyset_t;

/**
 * @brief Unpacked representation of a single 20-byte hash-chained Audit Log record.
 *
 * @note Serialized explicitly in Little-Endian wire/NVS layout without packed attributes.
 */
/* cppcheck-suppress misra-c2012-2.3 ; public API type used in Steps 3-5 */
/* cppcheck-suppress misra-c2012-2.4 ; public API type used in Steps 3-5 */
typedef struct {
    uint16_t log_id;                              /**< Monotonic sequence number in ring buffer. */
    uint32_t timestamp_utc;                       /**< Event Unix UTC timestamp from DS3231. */
    uint8_t  event_type;                          /**< Event code from `sl_log_event_t`. */
    uint8_t  result_code;                         /**< 0x00 on success, non-zero on error/denial. */
    uint8_t  pin_short_id[SL_PIN_SHORT_ID_SIZE];  /**< First 4B of PinHash_8B or battery mV. */
    uint8_t  chain_hash[SL_CHAIN_HASH_SIZE];      /**< SHA-256(prev_chain[8B] || body[12B])[0..7]. */
} sl_audit_log_record_t;

/**
 * @brief Return the packed semantic version of the `sl_sec` component.
 *
 * @return Packed 32-bit version encoded as (MAJOR << 16) | (MINOR << 8) | PATCH.
 */
uint32_t sl_sec_get_version(void);

#endif /* SL_TYPES_H */
