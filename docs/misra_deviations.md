# MISRA-C:2012 Compliance & Deviation Log (`sl_sec`)

## 1. Clean Boundary Principle

All custom security source and header files under `firmware/components/sl_sec/src/` and `firmware/components/sl_sec/include/` adhere strictly to **MISRA-C:2012** and are verified via:

1. Strict C11 compilation (`-std=c11 -Wall -Wextra -Werror -Wpedantic -Wconversion -Wsign-conversion -Wshadow -Wstrict-prototypes -Wmissing-prototypes -Wvla -Wundef -Wcast-qual -fno-common`) with AddressSanitizer and UndefinedBehaviorSanitizer.
2. Static analysis via `cppcheck --enable=all --std=c11 --inline-suppr --error-exitcode=1 --addon=misra`.

Third-party ESP-IDF libraries (`mbedtls`, `nvs_flash`, `esp_nimble`) are not 100% MISRA-C:2012 compliant. Direct calls to those external APIs are isolated inside thin wrapper functions, and any unavoidable MISRA-C deviations introduced by external headers or macros are suppressed line-by-line (`// cppcheck-suppress misra-c2012-X.Y`) and documented below.

## 2. Tool & Library-Scope Notes

| ID | Rule / Check | Scope / File | Rationale | Mitigation / Verification | Status |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `DEV-000` | Cppcheck `unusedFunction` (`--suppress=unusedFunction`) | `firmware/components/sl_sec/src/` | `sl_sec` is compiled as a standalone component library during static analysis; public API callers reside in `firmware/main/`, `sl_core/`, and `firmware/host_tests/`. | Public API entry points are verified by Unity Host Tests and ESP-IDF firmware linking (`idf.py build`). | Active |

## 3. Code Deviation Log

| ID | MISRA-C:2012 Rule | Scope / File | Rationale | Mitigation / Verification | Status |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `DEV-001` | Rule `8.7` (Advisory) | `firmware/components/sl_sec/src/sl_crypto.c`, `sl_offline_pin.c`, `sl_ble_proto.c` | Public library API functions (`sl_sec_get_version`, `sl_pin_*`, `sl_master_pin_*`, `sl_ble_*`, `sl_audit_log_append`) whose external callers reside in `firmware/main/`, `sl_core/`, `sl_ble_gatt.c`, and `firmware/host_tests/`, outside single-TU static analysis scope. | Targeted inline suppression (`cppcheck-suppress misra-c2012-8.7` / `staticFunction`); linkage verified by `idf.py build` and Unity Host Tests. | Active |
| `DEV-002` | Rules `2.3`, `2.4` & `2.5` (Advisory) | `firmware/components/sl_sec/include/sl_types.h`, `sl_storage.h` | Wire protocol enums (`sl_cmd_id_t`, `sl_resp_id_t`) whose enumerators are serialized into `uint8_t` BLE frame headers, plus capacity macros referenced in `sl_storage_nvs.c` and RAM mocks. | Targeted inline suppressions (`cppcheck-suppress misra-c2012-2.3` / `2.4` / `2.5`). | Active |
| `DEV-003` | Rule `21.6` (Required) | `firmware/components/sl_sec/src/sl_crypto.c` (`#else` `!ESP_PLATFORM` branch) | Host PC unit test build uses `<stdio.h>` (`fopen("/dev/urandom", "rb")`) solely when `ESP_PLATFORM` is undefined; target ESP32 firmware uses hardware `esp_fill_random()` without `<stdio.h>`. | Targeted inline suppression (`cppcheck-suppress misra-c2012-21.6`) guarded behind `#ifndef ESP_PLATFORM`. | Active |
| `DEV-004` | ESP-IDF / NimBLE Wrapper Boundary | `firmware/components/sl_sec/src/sl_ble_gatt.c`, `sl_storage_nvs.c` | Target-only ESP32 wrappers calling ESP-IDF v5.5.6 (`esp_nimble`, `nvs_flash`, `esp_timer`, FreeRTOS) APIs whose third-party headers/macros are outside portable host `cppcheck --addon=misra` scope. | Thin wrapper isolation (`sl_ble_proto` / `sl_offline_pin` remain 100% pure C), MISRA-style defensive guards, zero-warning `idf.py build`, and HIL testing (`tools/hil_test/test_ble_hil.py`). | Active |
