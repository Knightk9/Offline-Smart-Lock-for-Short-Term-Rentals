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

#endif /* SL_BLE_GATT_H */
