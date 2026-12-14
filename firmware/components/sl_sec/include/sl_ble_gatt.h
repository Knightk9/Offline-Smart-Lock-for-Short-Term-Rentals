/**
 * @file sl_ble_gatt.h
 * @brief ESP32 NimBLE GATT Server and Security Manager wrapper (`ENC_MITM`, LE SC, Max Bonds = 1).
 *
 * @note Bridges NimBLE GAP/GATT events (`RX_CMD`, `TX_RESP`, MTU updates, Passkey display)
 *       directly into the portable `sl_ble_proto` state machine.
 */

#ifndef SL_BLE_GATT_H
#define SL_BLE_GATT_H

#include "sl_ble_proto.h"
#include "sl_types.h"

/**
 * @brief GAP advertising policy mode for the SmartLock peripheral.
 */
/* cppcheck-suppress misra-c2012-2.3 ; used by ESP32 NimBLE wrapper */
/* cppcheck-suppress misra-c2012-2.4 ; used by ESP32 NimBLE wrapper */
typedef enum {
    SL_BLE_ADV_MODE_SETUP  = 0x00U, /**< Setup Mode (120s, 100ms, LE SC + OLED Passkey pairing). */
    SL_BLE_ADV_MODE_NORMAL = 0x01U  /**< Normal Mode (30s, 50ms, bonded Owner reconnect only). */
} sl_ble_gatt_adv_mode_t;

/**
 * @brief Callback invoked by NimBLE Security Manager to display the 6-digit pairing Passkey on OLED.
 *
 * @param[in] passkey   6-digit numeric pairing Passkey in `[0, 999999]`.
 * @param[in] user_ctx  Opaque pointer supplied via `sl_ble_gatt_config_t::passkey_user_ctx`.
 */
typedef void (*sl_ble_gatt_passkey_cb_t)(uint32_t passkey, void *user_ctx);

/**
 * @brief Configuration passed to `sl_ble_gatt_init()`.
 */
typedef struct {
    const char               *device_name;        /**< GAP local device name (e.g., `"SLOCK-C3D4"`). */
    sl_ble_ctx_t             *proto_ctx;          /**< Initialized `sl_ble_ctx_t` protocol handler. */
    sl_ble_gatt_passkey_cb_t  on_passkey_display; /**< Callback to render 6-digit Passkey on OLED. */
    void                     *passkey_user_ctx;   /**< Opaque pointer passed to `on_passkey_display`. */
} sl_ble_gatt_config_t;

/**
 * @brief Initialize NimBLE stack, SmartLock Control Service, and LE Secure Connections SMP.
 *
 * @param[in] cfg  Pointer to GATT configuration (`cfg` and `cfg->proto_ctx` must be non-NULL).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_CRYPTO_FAIL` on init failure.
 */
sl_status_t sl_ble_gatt_init(const sl_ble_gatt_config_t *cfg);

/**
 * @brief Send a GATT Notification payload over the `TX_RESP` characteristic.
 *
 * Compatible with `sl_ble_callbacks_t::send_notify`.
 *
 * @param[in] data      Buffer containing framed response or fallback chunk bytes.
 * @param[in] len       Number of bytes to send via ATT Notify.
 * @param[in] user_ctx  Opaque pointer (optional connection/context handle).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_STORAGE_IO` on BLE TX failure.
 */
sl_status_t sl_ble_gatt_send_notify(const uint8_t *data, size_t len, void *user_ctx);

/**
 * @brief Delete all stored NimBLE bond records (e.g., on `CMD_UNPAIR` or setup reset).
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` if NimBLE bond store clear fails.
 */
sl_status_t sl_ble_gatt_clear_bonds(void);

/**
 * @brief Start GAP advertising in either Setup Mode (120s) or Normal Mode (30s).
 *
 * @param[in] mode  Advertising mode (`SL_BLE_ADV_MODE_SETUP` or `SL_BLE_ADV_MODE_NORMAL`).
 *
 * @return `SL_OK` on success; `SL_ERR_INVALID_ARG` or `SL_ERR_CRYPTO_FAIL` on failure.
 */
sl_status_t sl_ble_gatt_start_adv(sl_ble_gatt_adv_mode_t mode);

/**
 * @brief Stop active GAP advertising if currently running.
 *
 * @return `SL_OK` on success; `SL_ERR_CRYPTO_FAIL` if NimBLE stop fails.
 */
sl_status_t sl_ble_gatt_stop_adv(void);

/**
 * @brief Schedule deferred disconnect and bond deletion after `RESP_OK` Notify completes.
 *
 * Intended for `sl_ble_callbacks_t::on_unpair` so the encrypted `RESP_OK` Notification
 * finishes over the air (~200 ms) before terminating the BLE link and clearing bonds.
 * If not currently connected, clears stored bonds immediately.
 *
 * @return `SL_OK` on success; `SL_ERR_STORAGE_IO` on bond wipe failure.
 */
sl_status_t sl_ble_gatt_disconnect_and_clear_bonds(void);

/**
 * @brief Check whether at least one bonded Owner peer exists in NimBLE storage.
 *
 * Safely returns `false` if the NimBLE GATT wrapper has not been initialized yet.
 *
 * @return `true` if a bond record is stored, `false` otherwise.
 */
bool sl_ble_gatt_has_bond(void);

#endif /* SL_BLE_GATT_H */
