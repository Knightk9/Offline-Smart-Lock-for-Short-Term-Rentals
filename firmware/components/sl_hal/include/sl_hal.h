/**
 * @file sl_hal.h
 * @brief Hardware Abstraction Layer (Layer 1) API for SmartLock ESP32 firmware.
 */

#ifndef SL_HAL_H
#define SL_HAL_H

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Initialize all SmartLock peripherals (I2C, OLED, DS3231, TTP229, TB6612, I/O, ADC).
 *
 * @return ESP_OK when core GPIOs/I2C bus initialize cleanly (OLED/DS3231 absence is logged cleanly).
 */
esp_err_t sl_hal_init(void);

/* --- 1. TTP229 Touch Keypad & Deep-Sleep Wakeup --- */

/**
 * @brief Poll TTP229 16-key keypad (non-blocking, debounced single-press edge trigger).
 *
 * @return ASCII character ('0'..'9', '*', '#') or '\0' if no new press.
 */
char sl_hal_keypad_get_key(void);

/**
 * @brief Read raw 16-bit pad touch bitmask from TTP229 (bit i = pad i+1 pressed).
 *
 * @return 16-bit mask where bit 0 corresponds to pad TP1.
 */
uint16_t sl_hal_keypad_read_raw(void);

/**
 * @brief Power off OLED/actuators, arm EXT0 (TTP229 SDO) + EXT1 (Setup), and enter Deep-sleep.
 */
void sl_hal_enter_deep_sleep(void);

/* --- 2. SSD1306 128x64 I2C OLED --- */

void sl_hal_oled_clear(void);
void sl_hal_oled_print_line(uint8_t line, const char *text); /* line: 0..3 */
void sl_hal_oled_show_passkey(uint32_t passkey_6d);
void sl_hal_oled_show_rtc_error(void);
bool sl_hal_oled_is_online(void);

/* --- 3. DS3231 Real-Time Clock --- */

/**
 * @brief Read current Unix UTC timestamp (seconds) from DS3231.
 *
 * @return ESP_OK if valid; ESP_ERR_INVALID_STATE if OSF == 1; ESP_FAIL on I2C/BCD error.
 */
esp_err_t sl_hal_rtc_get_utc(uint32_t *out_utc);

/**
 * @brief Write Unix UTC timestamp to DS3231 (24h mode) and clear OSF bit in register 0x0F.
 */
esp_err_t sl_hal_rtc_set_utc(uint32_t new_utc);

/**
 * @brief Return true if DS3231 responds over I2C and OSF == 0.
 */
bool sl_hal_rtc_is_healthy(void);

/* --- 4. Bolt Actuator (IRF9540N + TB6612FNG + N20 6V) --- */

esp_err_t sl_hal_lock_unlock(void);
esp_err_t sl_hal_lock_lock(void);
bool      sl_hal_lock_is_unlocked(void);

/* --- 5. Door Sensor, Setup Button, Battery ADC, Buzzer & LEDs --- */

bool     sl_hal_door_is_closed(void); /* 50 ms software debounced */
bool     sl_hal_setup_btn_pressed(void);
uint16_t sl_hal_battery_read_mv(void);

void sl_hal_buzzer_beep(uint16_t duration_ms, uint8_t repeat);
void sl_hal_led_set(bool green_on, bool red_on);

#ifdef __cplusplus
}
#endif

#endif /* SL_HAL_H */
