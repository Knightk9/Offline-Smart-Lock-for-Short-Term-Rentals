/**
 * @file hal_internal.h
 * @brief Internal sub-driver declarations inside `sl_hal`.
 */

#ifndef SL_HAL_INTERNAL_H
#define SL_HAL_INTERNAL_H

#include <stdbool.h>
#include <stdint.h>
#include "driver/i2c_master.h"
#include "esp_err.h"

esp_err_t            hal_i2c_init(void);
i2c_master_bus_handle_t hal_i2c_get_bus(void);
bool                 hal_i2c_lock(uint32_t timeout_ms);
void                 hal_i2c_unlock(void);

esp_err_t hal_oled_init(void);
void      hal_oled_power_off(void);

esp_err_t hal_rtc_init(void);

esp_err_t hal_keypad_init(void);

esp_err_t hal_lock_init(void);
void      hal_lock_cut_power(void);

esp_err_t hal_io_init(void);

#endif /* SL_HAL_INTERNAL_H */
