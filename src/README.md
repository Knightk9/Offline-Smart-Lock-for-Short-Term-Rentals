# `src/` — Firmware Implementation

Thư mục `src/` chứa toàn bộ mã nguồn cài đặt (`.c`) của firmware `Smart_Lock`. Các file được phân chia rõ ràng theo từng tầng kiến trúc để phục vụ phát triển song song giữa các thành viên và hỗ trợ biên dịch cho cả `PLATFORM=HOST` (unit-test trên PC) lẫn `PLATFORM=ESP32` (chạy trên mạch thật).

## Cây thư mục

```text
src/
├── main.c                      # Điểm vào chương trình (app_main / main), khởi tạo hệ thống và chạy FSM
│
│   # --- Tầng Core FSM & Storage (Member 3 — Độc lập phần cứng, build cho cả HOST & ESP32) ---
├── lock_fsm.c                  # Máy trạng thái chính (SLEEP, INPUT, VERIFY, UNLOCK, LOCKOUT, SETUP_PROVISION, BLE_SYNC)
├── pin_manager.c               # Xác thực Master PIN (6 số) & Offline Time-PIN (9 số: Phase 1 W/U/B & Phase 2 24h)
├── storage_manager.c           # Quản lý Whitelist (W<=199), Used (U<=32), Blacklist (B<=32), Audit Log vòng (200 bản ghi)
│
│   # --- Tầng Security & Crypto (Member 4 — Độc lập phần cứng, build cho cả HOST & ESP32) ---
├── crypto_engine.c             # HKDF-SHA256, AES-128-CBC + HMAC-SHA256 (constant-time), PBKDF2 (10k vòng), Hash-Chain
├── feistel_pin.c               # Thuật toán Offline Time-PIN 30-bit Balanced Feistel (15b+15b, 6 vòng) + Cycle-Walking
├── ble_protocol.c              # Đóng/mở khung gói tin nhị phân, quản lý Nonce 16B (<10s), điều phối lệnh & phân trang log
│
│   # --- Tầng HAL & Target ESP32 (Member 1 — Chỉ biên dịch khi PLATFORM=ESP32) ---
├── ble_gatt_esp32.c            # NimBLE GAP/SMP (OS Bonding LE SC + Passkey OLED, Max Bonds=1) & GATT Tunnel (RX_CMD/TX_RESP)
├── hal_i2c_oled_rtc.c          # Bus I2C dùng chung cho OLED SSD1306 & RTC DS3231 (đọc UTC+0, check cờ OSF chống tamper)
├── hal_keypad_gpio.c           # Quét bàn phím 4x4, đánh thức Deep-sleep (EXT1), nút Setup mặt trong, Reed Switch (debounce 50ms)
├── hal_actuator_power.c        # Điều khiển Servo MG996R (LEDC + ngắt nguồn MOSFET), Buzzer/LED, đo pin ADC1
├── hal_nvs_esp32.c             # Driver NVS Flash lưu trữ bền vững & HW TRNG (esp_fill_random)
│
│   # --- Tầng Mock cho HOST (Chỉ biên dịch khi PLATFORM=HOST) ---
└── hal_host_mock.c             # Giả lập Keypad/OLED/RTC/Servo/NVS trên PC để unit-test FSM, Crypto và 4 kịch bản tấn công
```

## Vai trò chi tiết từng nhóm file

### 1. Điểm vào ứng dụng
- **`main.c`**: Khởi tạo lớp HAL, Storage, Crypto, BLE và điều phối vòng lặp chính của máy trạng thái (`lock_fsm`).

### 2. Tầng Core FSM & Storage (Member 3 — Build cho cả `HOST` và `ESP32`)
- **`lock_fsm.c`**: Cài đặt máy trạng thái 7 chế độ của khóa, xử lý timeout, điều phối mở chốt (`< 1.0s`), tự động khóa lại sau `5s` khi Reed Switch xác nhận cửa đã đóng.
- **`pin_manager.c`**: Phân luồng mã PIN `6` số (Master PIN) và `9` số (Offline Time-PIN); thực thi Phase 1 (tra cứu nhanh `U`, `B`, `W`), Phase 2 (tìm `T` trong cửa sổ 24h khi `rtc_trusted == true`), và cơ chế khóa dần `60s -> 300s` sau 5 lần sai liên tiếp.
- **`storage_manager.c`**: Quản lý dữ liệu bền vững thông qua `hal_interface.h`: các tập `W`/`U`/`B`, bộ đếm `last_valid_utc` chống tua đồng hồ, và vòng đệm Audit Log 200 bản ghi nối chuỗi băm (`anchor_chain_hash[8B]`).

### 3. Tầng Security & Crypto (Member 4 — Build cho cả `HOST` và `ESP32`)
- **`crypto_engine.c`**: Cài đặt các hàm mật mã chuẩn xác từng byte theo JSON Test Vectors (HKDF-SHA256, AES-128-CBC, HMAC-SHA256 so sánh hằng thời gian, PBKDF2 10.000 vòng, SHA-256 Hash-Chain).
- **`feistel_pin.c`**: Cài đặt giải mã ngược 6 vòng Balanced Feistel 30-bit (`15b + 15b`) kết hợp Cycle-Walking, kiểm tra `AuthTag` 17-bit và tính `PinHash_8B` / `pin_short_id`.
- **`ble_protocol.c`**: Xử lý framing gói tin nhị phân BLE, cấp phát và hủy `Nonce` 16 byte dùng 1 lần (`< 10s`), kiểm tra `IS_RESPONSE` direction binding, và đóng gói phân trang `6` bản ghi log/frame.

### 4. Tầng HAL & Target ESP32 (Member 1 — Chỉ build khi `PLATFORM=ESP32`)
- **`ble_gatt_esp32.c`**: Cấu hình NimBLE GAP/SMP (chỉ 1 Owner Bond, `LE SC` + Passkey hiển thị trên OLED, `ENC_MITM`) và 2 Characteristic `RX_CMD` / `TX_RESP` (Notify).
- **`hal_i2c_oled_rtc.c`**: Giao tiếp bus `driver/i2c_master.h` dùng chung cho màn hình OLED SSD1306 và module RTC DS3231 (đọc thời gian UTC+0 và kiểm tra bit `OSF` phát hiện mất nguồn/tamper).
- **`hal_keypad_gpio.c`**: Quét ma trận phím 4×4, cấu hình ngắt `EXT1` đánh thức từ Deep-sleep, đọc nút cứng Setup mặt trong và cảm biến cửa Reed Switch (chống dội `50ms`).
- **`hal_actuator_power.c`**: Điều khiển xung PWM (LEDC) cho Servo MG996R kèm MOSFET ngắt nguồn khi không hoạt động, điều khiển Buzzer/LED và đọc điện áp pin qua `ADC1`.
- **`hal_nvs_esp32.c`**: Wrapper đọc/ghi NVS Flash trên ESP32 và gọi bộ sinh số ngẫu nhiên phần cứng `esp_fill_random()`.

### 5. Tầng Mock cho HOST (Chỉ build khi `PLATFORM=HOST`)
- **`hal_host_mock.c`**: Giả lập toàn bộ phần cứng (RAM-backed NVS, đồng hồ RTC giả lập, bàn phím, OLED/Servo log) để chạy kiểm thử tự động các module Core/Crypto và 4 kịch bản tấn công ngay trên PC.
