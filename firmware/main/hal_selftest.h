/**
 * @file hal_selftest.h
 * @brief Stage 1 interactive hardware bring-up selftest entry point.
 */

#ifndef SL_HAL_SELFTEST_H
#define SL_HAL_SELFTEST_H

/**
 * @brief Run one-shot actuator/LED/buzzer check followed by interactive 50 ms sensor/keypad loop.
 */
void sl_hal_selftest_run(void);

#endif /* SL_HAL_SELFTEST_H */
