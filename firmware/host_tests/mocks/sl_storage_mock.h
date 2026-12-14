/**
 * @file sl_storage_mock.h
 * @brief Host RAM mock storage backend implementing `sl_storage_if_t` for unit tests.
 */

#ifndef SL_STORAGE_MOCK_H
#define SL_STORAGE_MOCK_H

#include "sl_storage.h"

/**
 * @brief Return pointer to the singleton RAM mock `sl_storage_if_t` instance.
 *
 * @return Immutable pointer to static `sl_storage_if_t` vtable backed by RAM.
 */
const sl_storage_if_t *sl_storage_mock_get(void);

/**
 * @brief Reset all mock RAM state (secrets, PIN sets, logs, error injection) to factory defaults.
 */
void sl_storage_mock_reset(void);

/**
 * @brief Enable or disable simulated `SL_ERR_STORAGE_IO` failures across storage calls.
 *
 * @param[in] enable  `true` to force I/O failures; `false` for normal operation.
 */
void sl_storage_mock_set_io_error(bool enable);

#endif /* SL_STORAGE_MOCK_H */
