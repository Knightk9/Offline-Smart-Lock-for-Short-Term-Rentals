/**
 * @file lock_fsm.h
 * @brief Core 7-state deterministic FSM for SmartLock (`ThietKe_FSM.md` & `SPEC.md` §6).
 */

#ifndef SL_LOCK_FSM_H
#define SL_LOCK_FSM_H

#include <stdbool.h>
#include <stdint.h>
#include "sl_ble_proto.h"
#include "sl_offline_pin.h"
#include "sl_storage.h"
#include "sl_types.h"

/** @brief Frozen FSM timing constants (milliseconds). */
#define SL_FSM_INPUT_TIMEOUT_MS      10000U   /**< 10s keypad inactivity timeout. */
#define SL_FSM_AUTO_RELOCK_MS         5000U   /**< 5s continuous door-closed auto-relock. */
#define SL_FSM_BLE_ADV_WINDOW_MS     30000U   /**< 30s normal BLE advertising window. */
#define SL_FSM_SETUP_HOLD_MS          3000U   /**< 3s setup button hold to enter setup mode. */
#define SL_FSM_SETUP_TIMEOUT_MS     120000U   /**< 120s pairing window in SETUP_PROVISION. */
#define SL_FSM_RTC_WATERMARK_MS    3600000U   /**< 1h periodic NVS RTC watermark update. */
#define SL_FSM_FALLBACK_EPOCH_UTC  1797379200U /**< 2026-12-16 00:00:00Z fallback. */

/** @brief 7 operational states per `SPEC.md` §6. */
typedef enum {
    SL_STATE_SLEEP           = 0U,
    SL_STATE_INPUT           = 1U,
    SL_STATE_VERIFY          = 2U,
    SL_STATE_UNLOCK          = 3U,
    SL_STATE_LOCKOUT         = 4U,
    SL_STATE_SETUP_PROVISION = 5U,
    SL_STATE_BLE_SYNC        = 6U
} sl_fsm_state_t;

/** @brief Statically allocated SmartLock Core FSM context. */
typedef struct {
    sl_fsm_state_t         state;
    sl_keyset_t            keys;
    sl_pin_ctx_t           pin_ctx;
    sl_ble_ctx_t           ble_ctx;
    const sl_storage_if_t *storage;
    uint32_t               device_id;
    char                   device_name[16];
    bool                   provisioned;
    bool                   rtc_trusted;
    bool                   bolt_unlocked;
    bool                   prev_door_closed;
    bool                   adv_active;
    bool                   forced_alarm_latched;
    bool                   setup_hold_armed;
    volatile bool          pending_ble_unlock;
    volatile bool          pending_ble_unpair;
    volatile bool          pending_provision_done;
    volatile bool          pending_rtc_synced;
    char                   pin_buf[SL_PIN_DIGITS_LEN];
    uint8_t                pin_len;
    uint64_t               state_enter_ms;
    uint64_t               last_key_ms;
    uint64_t               adv_start_ms;
    uint64_t               setup_press_since_ms;
    uint64_t               door_closed_since_ms;
    uint64_t               lockout_expire_mono_ms;
    uint64_t               last_watermark_ms;
    uint64_t               last_ui_tick_ms;
} sl_fsm_ctx_t;

/**
 * @brief Initialize storage, RTC anti-tamper, keys/DEMO seed, PIN engine, and BLE stack.
 */
sl_status_t sl_fsm_init(sl_fsm_ctx_t *ctx, const sl_storage_if_t *storage);

/**
 * @brief Advance the deterministic FSM by one tick (recommended period: 20 ms).
 */
void sl_fsm_step(sl_fsm_ctx_t *ctx, uint64_t now_mono_ms);

/**
 * @brief Return the current FSM state.
 */
sl_fsm_state_t sl_fsm_get_state(const sl_fsm_ctx_t *ctx);

/**
 * @brief Helper to seed/update the PBKDF2-HMAC-SHA256 6-digit Master PIN in storage.
 */
sl_status_t sl_fsm_save_master_pin(const sl_storage_if_t *storage,
                                   const char pin_ascii[SL_MASTER_PIN_LEN]);

#endif /* SL_LOCK_FSM_H */
