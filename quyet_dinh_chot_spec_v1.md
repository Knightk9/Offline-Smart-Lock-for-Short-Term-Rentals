# BẢNG CHỐT KỸ THUẬT THỐNG NHẤT (FINAL DECISION SPEC v1.0)
**Dự án:** Khóa Cửa Thông Minh Ngoại Tuyến (Offline Smart Lock — ESP32 + DS3231 + Flutter App)  
**Trạng thái:** ĐÃ CHỐT CỨNG (Single Source of Truth — không còn phương án mở)  
**Ngày chốt:** 11/12/2026  

---

## Phần 1: Quyết Định Chốt 8 Điểm Mâu Thuẫn / Thiếu Hụt Kỹ Thuật

### 1. Thứ tự Byte (Endianness)
- **Chốt cứng:**
  - **Little-Endian** cho toàn bộ Payload nhị phân trên giao thức BLE (`GATT Profile`, các trường số nguyên trong gói lệnh/phản hồi, `batt_mv`, `log_id`, `timestamp_utc`, `start_idx`, `max_count`).
  - **Big-Endian (Network Byte Order)** cho toàn bộ chuỗi đầu vào hàm băm HMAC-SHA256, HKDF-SHA256 (`salt = uint32_BE(device_id)`) và thuật toán Offline Time-PIN Feistel (`DeviceID`, `T`, `d`, `L`, `R`).
- Mọi trường dữ liệu đều được khóa chéo bằng file JSON Test Vector chung giữa C (ESP32), Python (Reference) và Dart (Flutter).

### 2. Bảng Opcode BLE & Tham số Kéo Nhật Ký (`CMD_GET_LOGS`)
- **Chốt cứng bảng Opcode thống nhất** cho cả `GATT Profile`, `sl_types.h` và Flutter `SmartLockBleClient`:

| Opcode | Tên lệnh | Ghi chú Payload |
| :--- | :--- | :--- |
| `0x01` | `CMD_PROVISION_INIT` | Khởi tạo pha Provisioning |
| `0x02` | `CMD_PROVISION_CONFIRM` | Proof-of-Possession xác nhận `Master_Seed` |
| `0x10` | `CMD_HELLO` | Trao đổi `Nonce` phiên & trạng thái khóa |
| `0x20` | `CMD_UNLOCK` | Mở khóa từ Owner App qua BLE |
| `0x21` | `CMD_SYNC_TIME` | Đồng bộ giờ UTC xuống DS3231 & xóa cờ `RTC_TAMPER` |
| `0x22` | `CMD_GET_LOGS` | Tham số: `start_idx (uint16_LE) \|\| max_count (uint8)` (hỗ trợ resume khi đứt sóng) |
| `0x23` | `CMD_CHANGE_MASTER_PIN` | Đổi Master PIN 6 chữ số |
| `0x24` | `CMD_BLACKLIST_PIN` | Thu hồi trước hạn 1 mã Offline PIN: `pin_hash[8B] \|\| expire_hour_utc (uint32_LE)` (12B) |
| `0x30` | `CMD_UNPAIR` | Hủy ghép nối có xác thực & xóa sạch khóa hai đầu |

### 3. Chuẩn hóa Khóa `K_PIN (32B)`, HKDF-SHA256 & `DeviceID`
- **Chốt cứng:** Loại bỏ hoàn toàn `K_TOTP (20B)`. Sử dụng duy nhất bộ 3 khóa dẫn xuất từ `Master_Seed (32B)` bằng **HKDF-SHA256**:
  - `salt = uint32_BE(device_id)` (4 byte cuối địa chỉ MAC BLE của ESP32).
  - `K_ENC` (16 byte): `info = "BLE_ENC_V1"` (AES-128-CBC tầng BLE).
  - `K_MAC` (32 byte): `info = "BLE_MAC_V1"` (HMAC-SHA256 tầng BLE).
  - `K_PIN` (32 byte): `info = "PIN_FEISTEL_V1"` (khóa gốc cho thuật toán Offline Time-PIN Feistel).
- **Cập nhật gói `RESP_PROVISION_SEED`:** Bổ sung `device_id (4B, uint32_LE)` vào cuối gói phản hồi:
  `master_seed (32B) || confirm_nonce (16B) || device_id (4B) = 52 Bytes` (vừa gọn 1 gói Notify ở `MTU = 185B`).

### 4. Bên sinh `Master_Seed` khi Provisioning
- **Chốt cứng:** **ESP32 sinh `Master_Seed` (32 byte)** bằng bộ sinh số ngẫu nhiên phần cứng HW TRNG (`esp_fill_random`), gửi lên Flutter App trong `RESP_PROVISION_SEED`, và App phản hồi `CMD_PROVISION_CONFIRM` để chứng minh đã nhận đúng khóa.

### 5. Bổ sung tham số `IV`, `Nonce` và `Flags` trong API Interface
- **Chốt cứng:**
  - Trong `sl_crypto.h`: `sl_crypto_etm_encrypt` xuất tường minh `out_iv[16]`; `sl_crypto_etm_decrypt` nhận tường minh `iv[16]`.
  - Trong `smartlock_crypto_engine.dart`: `encryptBleFrame` và `decryptBleFrame` nhận tường minh `nonce` (`Uint8List`, 16B) và `flags` (`int`, 1B).

### 6. Audit Log 20 Bytes Hash-Chained (`FR-13`, `FR-10`, `FR-14`)
- **Chốt cứng cấu trúc bản ghi 20 Bytes cố định** (vòng đệm NVS 200 bản ghi):
  - `log_id` (2B, `uint16_LE`)
  - `timestamp_utc` (4B, `uint32_LE`)
  - `event_type` (1B, `uint8`)
  - `result_code` (1B, `uint8`)
  - `pin_short_id` (4B): 4 byte đầu của `PinHash_8B` (để App ánh xạ tên khách) hoặc `batt_mv` với sự kiện BLE.
  - `chain_hash` (8B): 8 byte đầu của `SHA-256(prev_chain_hash[8B] || record_bytes[0..11])`.
- **Phân trang BLE:** Kéo **6 bản ghi/trang** = `120B + 6B metadata = 126B plaintext` → padding `128B ciphertext` → tổng khung BLE `164B < 182B` (truyền gọn 1 gói Notify không phân mảnh ở `MTU = 185B`).
- **Xử lý quay vòng Ring Buffer:** Khi bản ghi thứ 201 ghi đè bản ghi cũ nhất, ESP32 lưu `chain_hash[8B]` của bản ghi bị ghi đè vào trường `anchor_chain_hash[8B]` trong NVS để App xác minh toàn vẹn chuỗi không bị đứt gãy.
- **Mã sự kiện `event_type` bổ sung:** `0x01 = BLE_UNLOCK`, `0x02 = PIN_UNLOCK`, `0x03 = MASTER_PIN_UNLOCK`, `0x04 = PIN_FAIL`, `0x05 = LOCKOUT_TRIGGERED`, `0x06 = BLE_REPLAY_REJECTED`, `0x07 = PIN_REVOKED`, `0x08 = RTC_TAMPER`, `0x09 = DOOR_FORCED_OPEN`.

### 7. Chốt phần Thành viên 1 (HAL + Thư viện ESP-IDF) & Thành viên 3 (Core FSM)
- **Bỏ hẳn Decoy PIN (`FR-12`):** Không hỗ trợ nhập số nhiễu ở đầu. Độ dài phím bấm được phân tách rạch ròi: **6 chữ số + `#`** = Master PIN; **9 chữ số + `#`** = Offline Time-PIN.
- **Master PIN (`FR-13`):** Cố định **6 chữ số**, lưu trong NVS dưới dạng **`PBKDF2-HMAC-SHA256`** (`Salt = 16 byte` ngẫu nhiên từ TRNG, `iterations = 10.000`, `dkLen = 32 byte`, dùng hàm `mbedtls_pkcs5_pbkdf2_hmac_ext()` có sẵn trong ESP-IDF).
- **Auto-Relock (`FR-03`):** Cố định **5 giây** sau khi cảm biến cửa xác nhận cửa đã khép kín.
- **Bố cục NVS Flash:** Active Whitelist `W` tối đa `199` mã (`16B/mã`), Used One-time `U` tối đa `32` mã, Blacklist `B` tối đa `32` mã, Audit Log tối đa `200` bản ghi (`20B/mã`).
- **Chốt thư viện phần mềm ESP-IDF v5.x cho từng khối của Thành viên 1 (dùng chung 1 bus `driver/i2c_master.h` để tránh xung đột driver legacy/v5):**

| Khối phần cứng (TV1) | Thư viện / Driver ESP-IDF v5.x chốt cứng | Ghi chú kỹ thuật |
| :--- | :--- | :--- |
| **Keypad 4×4 + Deep-sleep** | `driver/gpio.h` + `esp_sleep.h` (`EXT1` wakeup) | Quét ma trận tự viết (~80 dòng), không dùng thư viện ngoài để tối ưu dòng ngủ |
| **OLED SSD1306 (I2C 128×64)** | `espressif/esp_lcd_ssd1306` (`esp_lcd_panel_io_i2c` trên `driver/i2c_master.h`) | Dùng font bitmap 8×8 nội bộ (không kéo LVGL để tiết kiệm RAM cho NimBLE) |
| **DS3231 RTC (I2C)** | Driver C nhẹ (~100 dòng) viết trực tiếp trên `driver/i2c_master.h` | Chia sẻ chung bus I2C với OLED; đọc/ghi BCD Unix Time và đọc/xóa bit `OSF` (bit 7 thanh ghi `0x0F`) |
| **Motor / Servo chốt cửa** | `driver/ledc.h` (PWM 50 Hz cho Servo MG996R) + `driver/gpio.h` (MOSFET ngắt nguồn) | Cắt nguồn Servo sau khi đóng/mở xong để dòng giữ = 0 mA |
| **Buzzer & LED** | `driver/ledc.h` (còi thụ động) + `driver/gpio.h` (LED Đỏ/Xanh) | Phát âm báo trạng thái và cảnh báo `RTC_TAMPER` / `LOCKOUT` |
| **Door Sensor (Reed Switch)** | `driver/gpio.h` + `esp_timer.h` | Lọc nhiễu phần mềm (debounce) cố định `50 ms` |
| **Battery ADC** | `esp_adc/adc_oneshot.h` + `esp_adc/adc_cali.h` | Đọc điện áp pin quy đổi `mV` có hiệu chuẩn nội bộ ESP-IDF v5.x |
| **BLE Stack & Crypto** | `esp_nimble` + `mbedtls` (bật HW AES/SHA) | Hỗ trợ sẵn LE SC, Passkey OLED, `ENC_MITM`, NVS Encryption |

### 8. Chốt cứng cấu hình Feistel & Lockout
- **Thuật toán Offline Time-PIN:** Chốt cứng compile-time **`use_cycle_walking = true`** (Mạng Feistel cân bằng **30-bit `15b + 15b`**, 6 vòng, hàm vòng `HMAC-SHA256(K_T, "F" || uint8(i) || uint16_BE(X))`, phủ đều `000000000..999999999`) và **`enable_variance = false`** (`V = 1`, tối đa hóa **`AuthTag = 17-bit`**, FAR $\approx 1 / 62\,893$, thời gian tấn công trung bình $\approx 21{,}8$ ngày bấm liên tục).
- **Bố cục 30 bit bản rõ `P` (1 bit đệm `0` ở MSB + 29 bit dữ liệu):**
  - Bit `29` (1 bit): Padding cố định `0`.
  - Bit `28..19` (10 bit): `Duration` (`1..672` giờ với `Duration`; `0` với `One-time`/`Permanent`).
  - Bit `18..17` (2 bit): `PinType` (`00` = Duration, `01` = One-time, `10` = Permanent).
  - Bit `16..0` (17 bit): `AuthTag = Trunc_17(HMAC-SHA256(K_T, "AUTH" || uint16_BE(d) || uint8(type)))`.
- **Khóa bàn phím (Rate-Limiting):** Cố định lũy tiến **`60 giây → 300 giây`**: nhập sai 5 lần liên tiếp khóa `60 giây`; nếu tiếp tục sai thêm 5 lần nữa mà chưa có lần mở đúng xen giữa thì khóa `300 giây` (5 phút) cho mọi đợt sai tiếp theo.

---

## Phần 2: Quy Trình Chống Tấn Công Thời Gian DS3231 (`FR-14`)

Nhằm chống các hành vi thao túng đồng hồ trên khóa ngoại tuyến (tháo pin cúc áo CR2032 để reset thời gian về năm 2000, chích tín hiệu I2C tua ngược giờ về quá khứ để tái sử dụng mã hết hạn, hoặc cắt dây I2C), ESP32 áp dụng quy trình 3 bước bắt buộc:

### Bước 1: Phát hiện bất thường (chạy ngay khi khởi động và trước mỗi lần xác minh PIN)
1. **Lỗi giao tiếp I2C:** Đọc DS3231 gặp NACK/timeout → kích hoạt `RTC_TAMPER`.
2. **Cờ dừng dao động (`OSF`):** Đọc bit 7 (`OSF` — Oscillator Stop Flag) tại thanh ghi Status `0x0F` của DS3231. Nếu `OSF == 1` → kích hoạt `RTC_TAMPER`.
3. **Kiểm tra đơn điệu thời gian (Monotonic Watermark trên NVS):** ESP32 duy trì mốc `last_valid_utc` trên NVS (cập nhật định kỳ 1 lần/giờ khi hoạt động và ngay sau mỗi lần mở cửa hoặc `CMD_SYNC_TIME`). Nếu `now_utc < last_valid_utc` (thời gian chạy lùi), hoặc `now_utc < BUILD_EPOCH_UTC` (`2026-01-01`), hoặc nhảy cóc bất thường sang tương lai quá `30 ngày` khi không có `CMD_SYNC_TIME` → kích hoạt `RTC_TAMPER`.

### Bước 2: Phản ứng an toàn khi phát hiện `RTC_TAMPER`
1. Ghi cờ `rtc_trusted = false` bền vững vào NVS (không bị xóa khi rút nguồn reset ESP32).
2. Ghi sự kiện `0x08 (EVENT_RTC_TAMPER)` vào chuỗi Audit Log Hash-Chain và hiển thị cảnh báo `RTC ERR - SYNC BLE` trên OLED.
3. **Phân quyền truy cập trong trạng thái `rtc_trusted == false`:**
   - **CẤM tuyệt đối** toàn bộ mã **`Duration`** và **`One-time`**, đồng thời **tạm khóa Pha 2** (không cho kích hoạt mã mới qua giải mã thử 24 giờ để chặn kẻ gian tua đồng hồ về quá khứ).
   - **VẪN CHO PHÉP** mở khóa bằng các mã **`Permanent` đã kích hoạt hợp lệ trong bảng Active Whitelist `W`** (vì mã `Permanent` có `end_hour_utc = 0xFFFFFFFF`, không phụ thuộc đồng hồ hiện tại).
   - **VẪN CHO PHÉP** Chủ nhà mở bằng **BLE (`CMD_UNLOCK`)**, **Master PIN 6 số** và chìa cơ.

### Bước 3: Quy trình khôi phục có xác thực
- Duy nhất lệnh **`CMD_SYNC_TIME`** từ Owner App gửi qua kênh BLE đã Bonding (`ENC_MITM`) và xác thực `Encrypt-then-MAC` mới được phép ghi giờ UTC mới xuống DS3231, xóa bit `OSF = 0` trên thanh ghi `0x0F`, cập nhật `last_valid_utc = new_utc`, khôi phục `rtc_trusted = true` trên NVS và mở lại hoạt động cho mã `Duration`/`One-time` cùng Pha 2.

---

## Phần 3: Chốt Nền Tảng Triển Khai, Repo & Phần Cứng

1. **Firmware Khóa (TV1, TV3, TV4):** **C thuần trên ESP-IDF v5.x + NimBLE + mbedTLS**.
2. **Ứng dụng phía Chủ nhà (TV2):** **Flutter (Dart)** với 3 gói thư viện cố định:
   - BLE: `flutter_blue_plus`
   - Mật mã (AES-128-CBC, HMAC-SHA256, HKDF-SHA256, Feistel): `pointycastle`
   - Lưu khóa an toàn (Android Keystore / iOS Keychain): `flutter_secure_storage`
3. **Python & `pytest` trong Repo:** Chuyển `GEMINI.md` và `README.md` từ `CV_ENGINEERING` sang **Embedded IoT & Security (ESP-IDF C + Flutter Dart + Python Reference/Test)**. Python 3.11+ đóng vai trò **Reference Crypto Engine** tự động sinh file JSON Test Vector chung để đối chiếu 100% giữa C (`gcc` unit test) và Dart (`flutter test`), kèm 4 kịch bản kiểm thử tấn công BLE/Crypto (`NFR-06`).
4. **4 Ràng buộc Phần cứng (đưa toàn bộ vào `SPEC.md`):**
   - Tách đường nguồn Servo khỏi nguồn 3.3V cấp cho ESP32 + DS3231, gắn tụ lọc lớn + MOSFET cắt nguồn sau khi chốt quay xong (dòng giữ = 0 mA).
   - Dùng cảm biến từ Reed Switch có debounce `50 ms` để chỉ đẩy chốt tự động sau 5 giây khi cửa đã khép kín.
   - Bố trí cổng cấp nguồn khẩn cấp ngoài (USB-C 5V) và chìa cơ dự phòng; hộp pin đặt ở mặt trong cửa.
   - Ranh giới tin cậy: toàn bộ xác minh PIN, Nonce, HMAC và RTC Tamper chạy hoàn toàn bên trong ESP32, tuyệt đối không nhận lệnh mở khóa plaintext qua UART/Serial.
