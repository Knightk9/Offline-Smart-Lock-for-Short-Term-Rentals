/**
 * @file sl_ble_proto.h
 * @brief BLE v1.0 application-layer protocol handler, Encrypt-then-MAC framing, and 2-byte chunking.
 *
 * @note Handles all 9 opcodes (`0x01..0x30`), single-use 16B session Nonce anti-replay,
 *       paginated Audit Log responses (up to 6 x 20B records = 164B), and automatic
 *       2-byte Fallback Chunking when `negotiated_mtu < 185`.
 * @note MISRA-C:2012 static allocation: callers own `sl_ble_ctx_t` memory.
 */

#ifndef SL_BLE_PROTO_H
#define SL_BLE_PROTO_H

#include "sl_storage.h"
#include "sl_types.h"

/** @brief Maximum static frame buffer capacity in bytes (MISRA static allocation). */
#define SL_BLE_MAX_FRAME_SIZE 256U

/**
 * @brief Transport and application callbacks invoked by the BLE protocol state machine.
 */
typedef struct {
    /**
     * @brief Transmit a raw notification frame or chunk over GATT `TX_RESP`.
     * @param[in] data      Byte buffer to send over BLE Notify.
     * @param[in] len       Number of bytes to transmit (`<= negotiated_mtu - 3`).
     * @param[in] user_ctx  Opaque caller context pointer from `sl_ble_callbacks_t::user_ctx`.
     * @return `SL_OK` on success; error code if GATT notify fails.
     */
    sl_status_t (*send_notify)(const uint8_t *data, size_t len, void *user_ctx);

    /**
     * @brief Persist provisioned `Master_Seed` after `CMD_PROVISION_CONFIRM` succeeds.
     * @param[in] user_ctx  Opaque caller context pointer.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on NVS write error.
     */
    sl_status_t (*on_provision_confirm)(void *user_ctx);

    /**
     * @brief Apply synchronized UTC epoch (`CMD_SYNC_TIME`) to DS3231 RTC and clear `OSF`.
     * @param[in] utc_sec   New Unix UTC timestamp in seconds.
     * @param[in] user_ctx  Opaque caller context pointer.
     * @return `SL_OK` on success; `SL_ERR_RTC_TAMPER` or `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*on_sync_time)(uint32_t utc_sec, void *user_ctx);

    /**
     * @brief Actuate bolt unlock (`CMD_UNLOCK`) from authenticated Owner App.
     * @param[in] user_ctx  Opaque caller context pointer.
     * @return `SL_OK` on success; error code on hardware/motor fault.
     */
    sl_status_t (*on_unlock)(void *user_ctx);

    /**
     * @brief Fetch a page of up to `SL_LOGS_PER_PAGE` (6) 20-byte Audit Log records (`CMD_GET_LOGS`).
     * @param[in]  start_idx     0-based starting record index.
     * @param[in]  max_count     Maximum records requested (`1..6`).
     * @param[out] out_records   Output buffer receiving `(*out_count) * 20` raw record bytes.
     * @param[out] out_count     Actual number of records written (`0..6`).
     * @param[out] out_has_more  `true` if additional records remain beyond this page.
     * @param[in]  user_ctx      Opaque caller context pointer.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*on_get_logs)(uint16_t start_idx,
                               uint8_t max_count,
                               uint8_t *out_records,
                               uint8_t *out_count,
                               bool *out_has_more,
                               void *user_ctx);

    /**
     * @brief Update the 6-digit Master PIN (`CMD_CHANGE_MASTER_PIN`) via PBKDF2.
     * @param[in] new_pin   6 ASCII digit characters `'0'..'9'`.
     * @param[in] user_ctx  Opaque caller context pointer.
     * @return `SL_OK` on success; error code on invalid PIN or storage failure.
     */
    sl_status_t (*on_change_master_pin)(const char new_pin[SL_MASTER_PIN_LEN], void *user_ctx);

    /**
     * @brief Revoke an Offline Time-PIN (`CMD_BLACKLIST_PIN`) in Blacklist B.
     * @param[in] pin_hash     8-byte hash (`SHA-256(K_PIN || uint32_BE(C))[0..7]`).
     * @param[in] expire_hour  UTC hour after which the blacklist entry may expire.
     * @param[in] user_ctx     Opaque caller context pointer.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_FULL` or `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*on_blacklist_pin)(const uint8_t pin_hash[SL_PIN_HASH_SIZE],
                                    uint32_t expire_hour,
                                    void *user_ctx);

    /**
     * @brief Wipe credentials and BLE bonds upon authenticated `CMD_UNPAIR`.
     * @note  Invoked strictly AFTER encrypted `RESP_OK` has been passed to `send_notify`.
     *        ESP32 GATT handler waits ~150-200 ms after Notify completes before terminating/clearing bonds.
     * @param[in] user_ctx  Opaque caller context pointer.
     * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on failure.
     */
    sl_status_t (*on_unpair)(void *user_ctx);

    void *user_ctx; /**< Caller-supplied opaque pointer passed to all callbacks. */
} sl_ble_callbacks_t;

/**
 * @brief Caller-allocated state for the BLE v1.0 protocol, chunk reassembly, and session Nonce.
 */
typedef struct {
    sl_keyset_t        keys;                                  /**< Active derived key triple. */
    sl_ble_callbacks_t cbs;                                   /**< Registered transport/app callbacks. */
    uint16_t           negotiated_mtu;                        /**< Current ATT MTU (default 23B). */
    bool               connected;                             /**< `true` while BLE link is active. */
    bool               initialized;                           /**< `true` after `sl_ble_init()`. */
    bool               nonce_valid;                           /**< `true` when `session_nonce` is active. */
    uint8_t            session_nonce[SL_NONCE_SIZE];          /**< Single-use 16B challenge Nonce. */
    uint8_t            rx_buf[SL_BLE_MAX_FRAME_SIZE];         /**< Static reassembly buffer (256B). */
    size_t             rx_len;                                /**< Accumulated bytes in `rx_buf`. */
    uint8_t            rx_expected_seq;                       /**< Next expected fallback chunk index. */
    uint8_t            rx_total_chunks;                       /**< Expected total chunk count (`N`). */
    bool               rx_in_progress;                        /**< `true` during multi-chunk RX. */
    bool               provision_pending;                     /**< `true` awaiting `CMD_PROVISION_CONFIRM`. */
    uint8_t                 pending_seed[SL_KEY_SIZE_32B];        /**< Provisional TRNG `Master_Seed`. */
    uint8_t                 pending_confirm_nonce[SL_NONCE_SIZE]; /**< Provisional confirmation Nonce. */
    uint32_t                device_id;                            /**< 32-bit lock device identifier. */
    const sl_storage_if_t  *storage;                              /**< Optional attached storage vtable. */
    uint8_t                 lock_state;                           /**< Current bolt state (0=locked, 1=unlocked). */
    bool                    rtc_trusted;                          /**< Current DS3231 RTC trust status. */
    uint16_t                batt_mv;                              /**< Battery voltage (mV) for `RESP_OK`. */
    uint32_t                current_utc_sec;                      /**< Current UTC epoch (sec) for `RESP_OK`/Logs. */
    bool                    setup_mode;                           /**< `true` when lock accepts pairing/provisioning. */
    bool                    provisioned;                          /**< `true` once `Master_Seed` is committed. */
    uint8_t                 auth_fail_count;                      /**< Consecutive BLE auth/frame failures. */
} sl_ble_ctx_t;

/**
 * @brief Initialize the BLE protocol context using caller-allocated static memory.
 *
 * @param[out] ctx   Caller-allocated `sl_ble_ctx_t` instance to initialize.
 * @param[in]  keys  Initial derived `sl_keyset_t` (may be all-zero if lock is unprovisioned).
 * @param[in]  cbs   Callback table (`cbs->send_notify` must be non-NULL).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` if `ctx`, `keys`, `cbs`, or `cbs->send_notify` is NULL.
 */
sl_status_t sl_ble_init(sl_ble_ctx_t *ctx,
                        const sl_keyset_t *keys,
                        const sl_ble_callbacks_t *cbs);

/**
 * @brief Notify protocol layer of a new BLE connection and initial ATT MTU.
 *
 * Resets RX chunk reassembly state and clears any stale session Nonce.
 *
 * @param[in,out] ctx             Initialized `sl_ble_ctx_t` context.
 * @param[in]     negotiated_mtu  Initial ATT MTU in bytes (typically 23 before exchange).
 */
void sl_ble_on_connect(sl_ble_ctx_t *ctx, uint16_t negotiated_mtu);

/**
 * @brief Notify protocol layer of BLE disconnection; wipes session Nonce and RX buffers.
 *
 * @param[in,out] ctx  Initialized `sl_ble_ctx_t` context (no-op if NULL).
 */
void sl_ble_on_disconnect(sl_ble_ctx_t *ctx);

/**
 * @brief Update negotiated ATT MTU (disables chunking when `new_mtu >= 185`).
 *
 * @param[in,out] ctx      Initialized `sl_ble_ctx_t` context.
 * @param[in]     new_mtu  Newly negotiated ATT MTU in bytes.
 */
void sl_ble_on_mtu_changed(sl_ble_ctx_t *ctx, uint16_t new_mtu);

/**
 * @brief Process incoming bytes written to GATT `RX_CMD` characteristic.
 *
 * Reassembles 2-byte fallback chunks when `negotiated_mtu < 185`, authenticates and
 * decrypts Mode B frames (invalidating Nonce on use), and dispatches opcode handlers.
 *
 * @param[in,out] ctx   Initialized `sl_ble_ctx_t` context.
 * @param[in]     data  Pointer to incoming GATT write payload.
 * @param[in]     len   Length of `data` in bytes (`> 0`).
 *
 * @return `SL_ERR_CHUNK_INCOMPLETE` if awaiting more fallback chunks;
 *         `SL_OK` when a complete frame was processed;
 *         `SL_ERR_AUTH_FAIL`, `SL_ERR_REPLAY_DETECTED`, `SL_ERR_BUFFER_TOO_SMALL`,
 *         or `SL_ERR_INVALID_ARG` on protocol/security error.
 */
sl_status_t sl_ble_on_rx_chunk(sl_ble_ctx_t *ctx, const uint8_t *data, size_t len);

/**
 * @brief Replace the active keyset in `ctx` (e.g., upon Provisioning completion or Unpair).
 *
 * @param[in,out] ctx       Initialized `sl_ble_ctx_t` context.
 * @param[in]     new_keys  Pointer to new `sl_keyset_t` to copy into `ctx->keys`.
 */
void sl_ble_update_keys(sl_ble_ctx_t *ctx, const sl_keyset_t *new_keys);

/**
 * @brief Zeroize all keys, Nonces, provisional seeds, and RX buffers inside `ctx`.
 *
 * @param[in,out] ctx  `sl_ble_ctx_t` context to zeroize (no-op if NULL).
 */
void sl_ble_deinit(sl_ble_ctx_t *ctx);

/**
 * @brief Attach a storage vtable to `ctx` for `RESP_NONCE` anchor hashes, replay logs, and provisioning.
 *
 * @param[in,out] ctx      Initialized `sl_ble_ctx_t` context.
 * @param[in]     storage  Storage vtable pointer (may be NULL to detach).
 */
void sl_ble_attach_storage(sl_ble_ctx_t *ctx, const sl_storage_if_t *storage);

/**
 * @brief Update live lock telemetry reflected in `RESP_NONCE`, `RESP_OK`, and audit logs.
 *
 * @param[in,out] ctx              Initialized `sl_ble_ctx_t` context.
 * @param[in]     lock_state       Current bolt state (`0x00U` locked, `0x01U` unlocked).
 * @param[in]     rtc_trusted      `true` if DS3231 passed anti-tamper checks.
 * @param[in]     batt_mv          Battery voltage in millivolts.
 * @param[in]     current_utc_sec  Current Unix UTC timestamp in seconds.
 */
void sl_ble_set_runtime_state(sl_ble_ctx_t *ctx,
                              uint8_t lock_state,
                              bool rtc_trusted,
                              uint16_t batt_mv,
                              uint32_t current_utc_sec);

/**
 * @brief Configure device identifier and pairing lifecycle state (`setup_mode` / `provisioned`).
 *
 * @param[in,out] ctx          Initialized `sl_ble_ctx_t` context.
 * @param[in]     device_id    32-bit lock device identifier (last 4 bytes of BLE MAC).
 * @param[in]     setup_mode   `true` when lock is in physical Setup Mode.
 * @param[in]     provisioned  `true` when a `Master_Seed` has been committed.
 */
void sl_ble_set_provision_state(sl_ble_ctx_t *ctx,
                                uint32_t device_id,
                                bool setup_mode,
                                bool provisioned);

/**
 * @brief Serialize a 20-byte hash-chained Audit Log record and append it to `storage`.
 *
 * Computes `chain_hash[8] = SHA-256(prev_chain_hash[8] || body[12])[0..7]` using
 * `genesis_chain_hash = 0x00 * 8` when the ring buffer is empty.
 *
 * @param[in] storage       Initialized storage backend vtable.
 * @param[in] timestamp_utc Unix UTC timestamp (seconds) of the event.
 * @param[in] event_type    Event identifier (`SL_LOG_EVT_*`).
 * @param[in] result_code   Status code (`0x00U` on success, non-zero on error/denial).
 * @param[in] pin_short_id  4-byte identifier (`PinHash_8B[0..3]`, `batt_mv`, or zeros; NULL treated as zeros).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG`, `SL_ERR_CRYPTO_FAIL`, or `SL_ERR_STORAGE_IO` on error.
 */
sl_status_t sl_audit_log_append(const sl_storage_if_t *storage,
                                uint32_t timestamp_utc,
                                sl_log_event_t event_type,
                                uint8_t result_code,
                                const uint8_t pin_short_id[SL_PIN_SHORT_ID_SIZE]);

#endif /* SL_BLE_PROTO_H */
