# Coding Rules & MISRA-C:2004 Subset — `Smart_Lock` Firmware

- **Baseline:** MISRA-C:2004 (*Guidelines for the use of the C language in critical systems*)
- **Target Standard:** ISO C99 / C11 (ESP-IDF v5.x + HOST GCC)
- **Security Level:** `RED`
- **Phạm vi áp dụng:** Toàn bộ mã nguồn C do nhóm phát triển trong `src/` và `include/` (`common/`, `arch/`, `esp32/`).

---

## 1. Bộ nhớ & Tính tất định (Memory Safety & Determinism)

| MISRA Rule | Mức độ | Quy định bắt buộc | Áp dụng trong `Smart_Lock` |
| :--- | :--- | :--- | :--- |
| **Rule 20.4** | Required | **Cấm cấp phát động** (`malloc`, `calloc`, `realloc`, `free`). | Mọi bảng dữ liệu đều cấp phát tĩnh theo giới hạn `SPEC.md` (`W <= 199`, `U <= 32`, `B <= 32`, Audit Log `200` bản ghi, BLE buffer `<= 185B`). |
| **Rule 16.2** | Required | **Cấm đệ quy** (trực tiếp hoặc gián tiếp). | Đảm bảo độ sâu Stack xác định được tĩnh, tránh Stack Overflow trong task FreeRTOS/NimBLE. |
| **Rule 17.4** | Required | Chỉ dùng **chỉ số mảng** (`buf[i]`), không cộng/trừ con trỏ trực tiếp (`p++`, `*(p + i)`). | Bắt buộc khi đọc/ghi frame nhị phân BLE và xử lý chuỗi PIN. |
| **Rule 21.1** | Required | Luôn kiểm tra **biên mảng** và kiểm tra **`!= NULL`** trước khi dereference con trỏ. | Bắt buộc ở mọi hàm public trong `ble_protocol.c`, `crypto_engine.c`, `storage_manager.c`. |
| **Rule 9.1** | Required | Mọi **biến cục bộ (automatic)** phải được gán giá trị khởi tạo trước khi đọc. | Tránh đọc rác stack vào `IV`, `Nonce`, biến kết quả `is_valid`, mã lỗi `ret`. |

---

## 2. Kiểu dữ liệu, Ép kiểu & Phép toán Bit (Crypto & Feistel 30-bit)

| MISRA Rule | Mức độ | Quy định bắt buộc | Áp dụng trong `Smart_Lock` |
| :--- | :--- | :--- | :--- |
| **Rule 6.3** | Advisory *(Bắt buộc ở dự án này)* | Dùng kiểu cố định kích thước (`uint8_t`, `uint16_t`, `uint32_t`, `int32_t`, `bool`) thay cho `int`, `long`, `short`. | Đảm bảo **100% parity** khi biên dịch trên `PLATFORM=HOST` (64-bit) và `PLATFORM=ESP32` (32-bit). |
| **Rule 10.1** | Required | Không ép kiểu ngầm giữa `signed` và `unsigned`, hoặc thu hẹp kiểu dữ liệu. | Luôn ép kiểu tường minh khi chuyển đổi độ rộng hoặc truyền đối số hàm. |
| **Rule 10.5** | Required | Khi áp dụng `~` hoặc `<<` lên `uint8_t` / `uint16_t`, **ép kiểu ngay** về kiểu gốc. | Ví dụ: `(uint16_t)((uint16_t)val << 4U)` để vô hiệu hóa bẫy *integral promotion*. |
| **Rule 10.6** | Required | Mọi hằng số `unsigned` phải có hậu tố **`U`** (`0U`, `0x7FFFU`, `0x1FFFFU`, `1000000000UL`). | Áp dụng triệt để cho các mask bit trong `feistel_pin.c` và `ble_protocol.c`. |
| **Rule 12.7** | Required | **Cấm phép toán bitwise** (`<<`, `>>`, `&`, `|`, `^`, `~`) trên số có dấu (`signed`). | Toàn bộ thanh ghi, mask bit, Feistel `L`/`R` và chuyển đổi Endianness phải là `unsigned`. |
| **Rule 12.8** | Required | Số bit dịch (vế phải của `<<`, `>>`) phải nằm trong `[0 .. width - 1]`. | Kiểm tra cẩn thận khi ghép 30-bit Plaintext và tính `AuthTag` 17-bit (`(uint32_t)h[0] << 16U`). |

---

## 3. Luồng điều khiển & Máy trạng thái (FSM & Defensive Programming)

| MISRA Rule | Mức độ | Quy định bắt buộc | Áp dụng trong `Smart_Lock` |
| :--- | :--- | :--- | :--- |
| **Rule 14.8 & 14.9** | Required | Thân mọi `if`, `else`, `for`, `while`, `do...while` bắt buộc bọc trong **`{ ... }`**. | Tránh lỗi logic khi thêm lệnh mới vào các nhánh xác thực PIN/HMAC. |
| **Rule 14.10** | Required | Mọi chuỗi `if ... else if` phải kết thúc bằng nhánh **`else`** (xử lý lỗi hoặc ghi chú rõ lý do không hành động). | Đảm bảo mọi trường hợp ngoại lệ đều có đường xử lý an toàn. |
| **Rule 15.2 & 15.3** | Required | Mọi nhánh `case` khác rỗng phải kết thúc bằng **`break;`**; mọi `switch` phải có **`default:`** ở cuối. | Bắt buộc trong `lock_fsm.c` (7 trạng thái) và `ble_protocol.c` (dispatch `Opcode`). Nhánh `default:` phải xử lý **fail-safe**. |
| **Rule 13.1** | Required | **Cấm toán tử gán (`=`)** bên trong biểu thức điều kiện (`if`, `while`). | Chống nhầm `if (ok = 1)` thay cho `if (ok == 1)`. |
| **Rule 12.4** | Required | Vế phải của `&&` và `||` không được chứa **side-effect** (không tăng biến `i++`, không gọi hàm thay đổi trạng thái). | Tách lời gọi hàm ra biến trung gian trước khi đưa vào `if`. |
| **Rule 12.5** | Required | Các toán hạng phức tạp của `&&` và `||` phải bọc ngoặc đơn `( ... )`. | Ví dụ: `if ((a == 0U) && (b < MAX_LEN))`. |
| **Rule 14.1 & 14.4** | Required | Không có **unreachable code**; **cấm `goto`**. | Giữ luồng thực thi tuyến tính, dễ kiểm thử phủ nhánh. |

---

## 4. Xử lý lỗi, `const`-Correctness & Thư viện chuẩn

| MISRA Rule | Mức độ | Quy định bắt buộc | Áp dụng trong `Smart_Lock` |
| :--- | :--- | :--- | :--- |
| **Rule 16.10** | Required | **Bắt buộc kiểm tra mã lỗi trả về** của mọi hàm có trả về trạng thái lỗi. | Không bao giờ bỏ qua kết quả của `mbedtls_*`, `nvs_*`, `i2c_master_*` (lỗi I2C DS3231 phải lập tức đặt `rtc_trusted = false`). |
| **Rule 20.3** | Required | Kiểm tra tính hợp lệ của **tham số đầu vào** trước khi gọi hàm thư viện/nội bộ. | Kiểm tra độ dài payload BLE, độ dài PIN (`6` hoặc `9` chữ số `'0'..'9'`), phạm vi `Duration` (`1..672`). |
| **Rule 16.7** | Advisory *(Bắt buộc ở dự án này)* | Tham số con trỏ chỉ đọc phải khai báo **`const`** (`const uint8_t *buf`). | Bảo vệ khóa (`K_ENC`, `K_MAC`, `K_PIN`) và dữ liệu đầu vào không bị ghi đè nhầm. |
| **Rule 11.5** | Required | **Cấm ép kiểu làm mất `const` hoặc `volatile`**. | Không ép `(uint8_t *)` từ `const uint8_t *`. |
| **Rule 11.4** | Advisory | Hạn chế ép kiểu con trỏ giữa 2 kiểu đối tượng khác nhau (ví dụ `uint8_t *` -> `uint32_t *`). | Dùng hàm helper đọc/ghi byte theo **Little-Endian / Big-Endian** để tránh lỗi alignment và endianness. |
| **Rule 20.9** | Required | Không dùng `<stdio.h>` (`printf`, `scanf`...) trực tiếp trong code production. | Mọi log debug phải đi qua macro trong `platform.h` để có thể tắt sạch khi build release. |
| **Rule 20.10** | Required | **Cấm `atoi`, `atol`, `atof`** (undefined behavior khi chuỗi lỗi). | Tự viết hàm parse chuỗi số PIN keypad kiểm tra từng ký tự `'0'..'9'`. |
| **Rule 20.11 & 20.12** | Required | **Cấm `abort`, `exit`, `getenv`, `system`** và **cấm `<time.h>`**. | Thời gian quản lý bằng `uint32_t` UTC+0 đọc từ DS3231 RTC. |

---

## 5. Đóng gói Module, Header & Preprocessor

| MISRA Rule | Mức độ | Quy định bắt buộc | Áp dụng trong `Smart_Lock` |
| :--- | :--- | :--- | :--- |
| **Rule 8.1 & 8.3** | Required | Mọi hàm phải có **prototype** rõ ràng; kiểu tham số và kiểu trả về ở `.h` và `.c` phải khớp tuyệt đối. | Hàm không tham số phải ghi rõ `(void)` (**Rule 16.5**). |
| **Rule 8.5** | Required | **Không định nghĩa biến hoặc hàm** trong file `.h` (trừ macro/typedef/struct/extern). | Ngăn lỗi *multiple definition* khi nhiều file `.c` include cùng một header. |
| **Rule 8.8 & 8.10** | Required | Mọi hàm và biến chỉ dùng nội bộ trong 1 file `.c` bắt buộc khai báo **`static`**. | Cô lập hoàn toàn `Master_Seed`, `K_ENC`, `K_MAC`, `K_PIN`, `Nonce` trong module sở hữu; tránh xung đột symbol giữa 4 thành viên. |
| **Rule 19.15** | Required | Mọi file `.h` bắt buộc có **Include Guard** (`#ifndef ... #define ... #endif`). | Tên guard viết HOA khớp tên file, ví dụ `LOCK_FSM_H`. |
| **Rule 19.4 & 19.10** | Required | Mọi tham số trong function-like macro phải bọc ngoặc `(x)`; macro nhiều câu lệnh phải bọc **`do { ... } while (0)`** (không dấu `;` ở cuối). | Ưu tiên hàm `static inline` thay cho function-like macro (**Rule 19.7**). |

---

## 6. Quy tắc Bảo mật Bổ sung cho `Smart_Lock` (Security Level `RED`)

1. **So sánh hằng thời gian (Constant-Time Compare):** Mọi phép so sánh `HMAC-SHA256`, `AuthTag`, `PBKDF2` hash tuyệt đối **không dùng `memcmp()`** (vì thoát sớm gây Timing Attack). Phải dùng hàm so sánh hằng thời gian duyệt hết toàn bộ byte.
2. **Xóa sạch dữ liệu nhạy cảm trên Stack (Zeroization):** Trước khi thoát hàm có chứa bản rõ PIN, `Master_Seed`, `K_T` hoặc buffer giải mã BLE, phải xóa sạch bộ nhớ bằng hàm không bị compiler tối ưu bỏ (ví dụ `mbedtls_platform_zeroize()` hoặc vòng lặp qua `volatile uint8_t *`).
3. **Fail-Safe mặc định:** Mọi biến kết quả xác thực phải khởi tạo ở trạng thái **từ chối (`false` / `SL_ERR_DENIED`)** và chỉ chuyển sang cho phép khi vượt qua toàn bộ điều kiện kiểm tra.

---

## 7. Ngoại lệ Dự án (Project Deviations — theo MISRA-C:2004 mục 4.3.2)

Các quy tắc sau được phép ngoại lệ có kiểm soát trong `Smart_Lock`:

| Rule | Lý do ngoại lệ | Biện pháp kiểm soát an toàn |
| :--- | :--- | :--- |
| **Rule 1.1 & 2.2** (C90 & cấm comment `//`) | ESP-IDF v5.x và `mbedTLS` yêu cầu chuẩn **C99/C11** (`stdint.h`, `stdbool.h`, `static inline`, `//`). | Cố định `-std=c99` trong `Makefile` cho cả `HOST` và `ESP32`. |
| **Rule 3.6** (Mọi thư viện phải chuẩn MISRA) | Không thể sửa mã nguồn bên thứ 3 (ESP-IDF, NimBLE, mbedTLS). | Chỉ áp dụng chặt chẽ bộ quy tắc này cho code nhóm viết trong `src/` và `include/`. |
| **Rule 14.7** (Chỉ 1 `return` ở cuối hàm) | Guard-clause kiểm tra `NULL`/tham số lỗi ở đầu hàm giúp giảm lồng `if` sâu và dễ đọc hơn. | Bắt buộc giữ **1 điểm thoát duy nhất** ở các hàm có dữ liệu nhạy cảm cần zeroize hoặc cần nhả tài nguyên (mutex/I2C/MOSFET). |

---

## 8. Cờ Biên dịch Khuyến nghị trong `Makefile` (Tự động bắt lỗi)

Để trình biên dịch tự động kiểm tra tối đa các quy tắc trên ngay khi build `PLATFORM=HOST` và `PLATFORM=ESP32`, sử dụng bộ cờ sau:

```makefile
CFLAGS += -std=c99 -Wall -Wextra -Werror \
          -Wconversion -Wsign-conversion -Wshadow \
          -Wstrict-prototypes -Wmissing-prototypes \
          -Wswitch-default -Wswitch-enum \
          -Wundef -Wcast-qual -Wwrite-strings
```

---

## 9. Checklist Review Trước Khi Commit / Merge

- [ ] Không dùng `malloc`/`calloc`/`realloc`/`free`, không đệ quy, không `goto`.
- [ ] Mọi biến số đều dùng `uint8_t`/`uint16_t`/`uint32_t`/`int32_t`; hằng unsigned có hậu tố `U`; không bitwise trên số `signed`.
- [ ] Mọi `if`/`else`/`for`/`while` có `{ }`; mọi `switch` có `default:` và `break;`.
- [ ] Mọi con trỏ đầu vào đã kiểm tra `!= NULL`; mọi mảng đã kiểm tra biên; mọi mã lỗi trả về đã được xử lý.
- [ ] Hàm/biến nội bộ file `.c` đã gắn `static`; file `.h` có include guard và không chứa định nghĩa biến/hàm.
- [ ] Đã dùng constant-time compare cho mật mã và zeroize buffer nhạy cảm trước khi thoát hàm.
- [ ] Biên dịch sạch với `make PLATFORM=HOST` (0 warning với `-Werror`).
