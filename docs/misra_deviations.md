# MISRA-C:2012 Coding Rules, Compliance & Deviation Log (`Smart_Lock`)

Tài liệu hợp nhất duy nhất cho quy chuẩn lập trình C an toàn và nhật ký ngoại lệ (gộp từ `rule.md` và `docs/misra_deviations.md`).

- **Baseline:** **MISRA-C:2012** *(cập nhật từ subset MISRA-C:2004 ban đầu)*
- **Target Standard:** ISO C11 (Host unit tests & `sl_sec`) / ESP-IDF v5.x
- **Security Level:** `RED`
- **Phạm vi áp dụng:** Toàn bộ mã nguồn C do nhóm viết trong `firmware/components/sl_sec/`, `firmware/components/sl_hal/` và `firmware/main/`.

---

## 1. Clean Boundary Principle & Verification

1. Biên dịch chặt với sanitizer trên Host:
   ```makefile
   CFLAGS += -std=c11 -Wall -Wextra -Werror -Wpedantic \
             -Wconversion -Wsign-conversion -Wshadow \
             -Wstrict-prototypes -Wmissing-prototypes \
             -Wvla -Wundef -Wcast-qual -fno-common
   ```
   *(Chạy kèm AddressSanitizer & UndefinedBehaviorSanitizer trong `firmware/host_tests/`.)*
2. Phân tích tĩnh:
   ```bash
   cppcheck --enable=all --std=c11 --inline-suppr --error-exitcode=1 --addon=misra
   ```
3. Các thư viện bên thứ ba của ESP-IDF (`mbedtls`, `nvs_flash`, `esp_nimble`) được cô lập trong lớp bao mỏng (`sl_ble_gatt.c`, `sl_storage_nvs.c`). Ngoại lệ phát sinh do ranh giới thư viện/phạm vi đơn tệp phải ghi rõ bằng `// cppcheck-suppress misra-c2012-X.Y` và liệt kê tại Mục 4.

---

## 2. Quy Tắc Lập Trình An Toàn Bắt Buộc (Subset Cốt Lõi)

| Nhóm | Quy định bắt buộc trong `Smart_Lock` |
| :--- | :--- |
| **Bộ nhớ & Tất định** | **Cấm cấp phát động** (`malloc`, `calloc`, `realloc`, `free`), **cấm đệ quy**, **cấm VLA**. Mọi bảng (`W<=199`, `U<=32`, `B<=32`, Log `200`, BLE `<=185B`) cấp phát tĩnh. |
| **Con trỏ & Biên mảng** | Ưu tiên chỉ số mảng (`buf[i]`), kiểm tra `!= NULL` và kiểm tra biên mảng trước khi truy xuất. Khởi tạo mọi biến cục bộ trước khi đọc. |
| **Kiểu dữ liệu & Bitwise** | Dùng kiểu cố định kích thước (`uint8_t`, `uint16_t`, `uint32_t`, `int32_t`, `bool`). Ép kiểu tường minh; gắn hậu tố `U` cho hằng unsigned; **cấm bitwise trên `signed`**; cẩn thận *integral promotion* và phạm vi dịch bit. |
| **Luồng điều khiển & FSM** | Mọi `if`/`else`/`for`/`while` bọc `{ }`; chuỗi `if...else if` kết thúc bằng `else`. Mọi `switch` có `default:` **fail-safe** và `break;`. Cấm gán `=` trong điều kiện, cấm `goto`, cấm side-effect trong vế phải `&&`/`\|\|`. |
| **Xử lý lỗi & `const`** | Bắt buộc kiểm tra mã lỗi trả về của `mbedtls_*`, `nvs_*`, `i2c_master_*` (lỗi I2C DS3231 -> `rtc_trusted = false`). Con trỏ chỉ đọc phải gắn `const`; cấm ép bỏ `const`/`volatile`. |
| **Thư viện chuẩn** | Không gọi trực tiếp `<stdio.h>` trong code ESP32 production (trừ nhánh Host test `DEV-003`). Cấm `atoi`/`atol`/`atof`, `abort`/`exit`/`getenv`/`system`, `<time.h>`. |
| **Đóng gói Module** | Hàm/biến nội bộ file `.c` phải gắn `static`. File `.h` có include guard, ghi rõ `(void)` cho hàm không tham số, không định nghĩa biến/hàm trong `.h`. |

---

## 3. Quy Tắc Bảo Mật Bổ Sung (Security Level `RED`)

1. **Constant-Time Compare:** Mọi phép so sánh `HMAC-SHA256`, `AuthTag`, `PBKDF2` hash **cấm dùng `memcmp()`**; dùng hàm so sánh hằng thời gian duyệt đủ byte.
2. **Zeroization:** Xóa sạch bản rõ PIN, `Master_Seed`, `K_T` và buffer giải mã bằng `mbedtls_platform_zeroize()` trước khi thoát hàm (giữ 1 điểm thoát duy nhất cho hàm cần zeroize/nhả tài nguyên).
3. **Fail-Safe Default:** Mọi biến xác thực khởi tạo là **từ chối (`false` / `SL_ERR_DENIED`)**.

---

## 4. Tool & Library-Scope Notes (`sl_sec`)

| ID | Rule / Check | Scope / File | Rationale | Mitigation / Verification | Status |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `DEV-000` | Cppcheck `unusedFunction` (`--suppress=unusedFunction`) | `firmware/components/sl_sec/src/` | `sl_sec` is compiled as a standalone component library during static analysis; public API callers reside in `firmware/main/`, `sl_core/`, and `firmware/host_tests/`. | Public API entry points are verified by Unity Host Tests and ESP-IDF firmware linking (`idf.py build`). | Active |

---

## 5. Code Deviation Log (`sl_sec`)

| ID | MISRA-C:2012 Rule | Scope / File | Rationale | Mitigation / Verification | Status |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `DEV-001` | Rule `8.7` (Advisory) | `firmware/components/sl_sec/src/sl_crypto.c`, `sl_offline_pin.c`, `sl_ble_proto.c` | Public library API functions (`sl_sec_get_version`, `sl_pin_*`, `sl_master_pin_*`, `sl_ble_*`, `sl_audit_log_append`) whose external callers reside in `firmware/main/`, `sl_core/`, `sl_ble_gatt.c`, and `firmware/host_tests/`, outside single-TU static analysis scope. | Targeted inline suppression (`cppcheck-suppress misra-c2012-8.7` / `staticFunction`); linkage verified by `idf.py build` and Unity Host Tests. | Active |
| `DEV-002` | Rules `2.3`, `2.4` & `2.5` (Advisory) | `firmware/components/sl_sec/include/sl_types.h`, `sl_storage.h` | Wire protocol enums (`sl_cmd_id_t`, `sl_resp_id_t`) whose enumerators are serialized into `uint8_t` BLE frame headers, plus capacity macros referenced in `sl_storage_nvs.c` and RAM mocks. | Targeted inline suppressions (`cppcheck-suppress misra-c2012-2.3` / `2.4` / `2.5`). | Active |
| `DEV-003` | Rule `21.6` (Required) | `firmware/components/sl_sec/src/sl_crypto.c` (`#else` `!ESP_PLATFORM` branch) | Host PC unit test build uses `<stdio.h>` (`fopen("/dev/urandom", "rb")`) solely when `ESP_PLATFORM` is undefined; target ESP32 firmware uses hardware `esp_fill_random()` without `<stdio.h>`. | Targeted inline suppression (`cppcheck-suppress misra-c2012-21.6`) guarded behind `#ifndef ESP_PLATFORM`. | Active |
| `DEV-004` | ESP-IDF / NimBLE Wrapper Boundary | `firmware/components/sl_sec/src/sl_ble_gatt.c`, `sl_storage_nvs.c` | Target-only ESP32 wrappers calling ESP-IDF v5.5.6 (`esp_nimble`, `nvs_flash`, `esp_timer`, FreeRTOS) APIs whose third-party headers/macros are outside portable host `cppcheck --addon=misra` scope. | Thin wrapper isolation (`sl_ble_proto` / `sl_offline_pin` remain 100% pure C), MISRA-style defensive guards, zero-warning `idf.py build`, and HIL testing (`tools/hil_test/test_ble_hil.py`). | Active |

---

## 6. Checklist Review Trước Khi Commit / Merge

- [ ] Không dùng `malloc`/`calloc`/`realloc`/`free`, không đệ quy, không VLA, không `goto`.
- [ ] Kiểu nguyên cố định kích thước; hằng unsigned có hậu tố `U`; không bitwise trên số `signed`.
- [ ] Mọi `if`/`else`/`for`/`while` có `{ }`; mọi `switch` có `default:` fail-safe và `break;`.
- [ ] Đã kiểm tra `!= NULL`, biên mảng và mã lỗi trả về; hàm/biến nội bộ gắn `static`.
- [ ] Đã dùng constant-time compare cho mật mã và zeroize buffer nhạy cảm trước khi thoát hàm.
- [ ] Biên dịch 0 cảnh báo (`-Werror`) trên Host tests và `idf.py build`.
