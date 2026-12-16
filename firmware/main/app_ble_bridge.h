/**
 * @file app_ble_bridge.h
 * @brief Bridge connecting `sl_ble_proto` / `sl_ble_gatt` callbacks to `lock_fsm` and `sl_hal`.
 */

#ifndef SL_APP_BLE_BRIDGE_H
#define SL_APP_BLE_BRIDGE_H

#include "lock_fsm.h"
#include "sl_types.h"

/**
 * @brief Initialize `sl_ble_proto` and NimBLE `sl_ble_gatt` with FSM callbacks.
 */
sl_status_t app_ble_bridge_init(sl_fsm_ctx_t *ctx, bool initial_setup_mode);

/**
 * @brief Push latest lock state, RTC trust, battery mV, and UTC epoch into `ble_ctx`.
 */
void app_ble_bridge_sync_telemetry(sl_fsm_ctx_t *ctx, uint32_t now_utc_sec);

#endif /* SL_APP_BLE_BRIDGE_H */
