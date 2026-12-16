/**
 * @file sl_board_pins.h
 * @brief Single source of truth for ESP32-WROOM-32 GPIO mapping per `Sodocha.md`.
 *
 * @note Avoids SPI Flash (GPIO 6..11), UART0 (GPIO 1, 3), Strapping pins (0, 2, 5, 12, 15),
 *       and BLE-conflicting ADC2 channels.
 */

#ifndef SL_BOARD_PINS_H
#define SL_BOARD_PINS_H

#include "driver/gpio.h"
#include "esp_adc/adc_oneshot.h"
#include "sdkconfig.h"

/* Fallback defaults when building outside custom Kconfig overrides */
#ifndef CONFIG_SL_TTP229_ACTIVE_LOW
#define CONFIG_SL_TTP229_ACTIVE_LOW 1
#endif

#ifndef CONFIG_SL_TTP229_4X4_PHONE_MAP
#define CONFIG_SL_TTP229_4X4_PHONE_MAP 0
#endif

#ifndef CONFIG_SL_MOTOR_TRAVEL_MS
#define CONFIG_SL_MOTOR_TRAVEL_MS 400
#endif

#ifndef CONFIG_SL_MOTOR_PWM_DUTY
#define CONFIG_SL_MOTOR_PWM_DUTY 230
#endif

#ifndef CONFIG_SL_MOTOR_INVERT_DIR
#define CONFIG_SL_MOTOR_INVERT_DIR 0
#endif

#ifndef CONFIG_SL_BUZZER_PASSIVE
#define CONFIG_SL_BUZZER_PASSIVE 0
#endif

/* Shared I2C Bus (SSD1306 OLED 0x3C + DS3231 RTC 0x68, 4.7k pull-ups to 3.3V) */
#define SL_I2C_PORT_NUM           I2C_NUM_0
#define SL_PIN_I2C_SDA            GPIO_NUM_21
#define SL_PIN_I2C_SCL            GPIO_NUM_22
#define SL_I2C_FREQ_HZ            100000U
#define SL_I2C_TIMEOUT_MS         50
#define SL_I2C_ADDR_OLED          0x3CU
#define SL_I2C_ADDR_DS3231        0x68U

/* TTP229 16-key Touch Keypad (2-wire serial; SDO is RTC GPIO for EXT0 wakeup) */
#define SL_PIN_TTP229_SCL         GPIO_NUM_25
#define SL_PIN_TTP229_SDO         GPIO_NUM_26

/* High-side 6V Motor Power Switch (C1815 -> P-MOSFET IRF9540N, HIGH = ON) */
#define SL_PIN_MOTOR_MOSFET       GPIO_NUM_19

/* TB6612FNG H-Bridge + GA12-N20 6V Bolt Motor */
#define SL_PIN_TB6612_AIN1        GPIO_NUM_13
#define SL_PIN_TB6612_AIN2        GPIO_NUM_14
#define SL_PIN_TB6612_PWMA        GPIO_NUM_18
#define SL_PIN_TB6612_STBY        GPIO_NUM_27

/* Indicators, Sensors & Battery ADC */
#define SL_PIN_BUZZER             GPIO_NUM_23 /* C1815 NPN -> 5V Buzzer (HIGH = ON) */
#define SL_PIN_LED_GREEN          GPIO_NUM_16
#define SL_PIN_LED_RED            GPIO_NUM_17

#define SL_PIN_BATT_ADC_GPIO      GPIO_NUM_34 /* Input-only, 10k/10k divider + 100nF */
#define SL_BATT_ADC_UNIT          ADC_UNIT_1
#define SL_BATT_ADC_CHANNEL       ADC_CHANNEL_6
#define SL_BATT_DIVIDER_NUM       2U

#define SL_PIN_DOOR_SENSOR        GPIO_NUM_35 /* Input-only, ext 10k pull-up; LOW = closed */
#define SL_DOOR_DEBOUNCE_MS       50U

#define SL_PIN_SETUP_BTN          GPIO_NUM_36 /* Input-only (VP), ext 10k pull-up; LOW = pressed */

#endif /* SL_BOARD_PINS_H */
