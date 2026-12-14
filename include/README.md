# `include/` — Public Interfaces & Hardware Abstraction

Thư mục `include/` chứa toàn bộ các file header (`.h`) của firmware `Smart_Lock`. Theo đúng mô hình phân tầng **Application – Architecture – Platform**, các header được tách thành 3 lớp để đảm bảo logic nghiệp vụ và mật mã hoàn toàn độc lập với phần cứng ESP32, cho phép biên dịch và kiểm thử song song trên cả `HOST` (PC) và `ESP32`.

## Cây thư mục

```text
include/
├── common/                     # Header dùng chung, độc lập phần cứng (Application & Abstraction Layer)
│   ├── platform.h              # Compile-time switch (#ifdef HOST vs #ifdef ESP32), macro log, entry-point
│   ├── lock_config.h           # Hằng số toàn cục (size W/U/B/Log, timeout, UUID BLE, Opcode, ngưỡng lockout)
│   ├── lock_fsm.h              # Khai báo trạng thái, sự kiện và API của máy trạng thái chính
│   ├── pin_manager.h           # API xác thực Master PIN / Offline Time-PIN, lockout 60s->300s & rtc_trusted
│   ├── storage_manager.h       # Cấu trúc bản ghi Audit Log 20B, anchor_chain_hash[8B], API đọc/ghi W/U/B/Log
│   ├── crypto_engine.h         # API dẫn xuất khóa (K_ENC, K_MAC, K_PIN), Encrypt-then-MAC, PBKDF2
│   ├── feistel_pin.h           # API giải mã 30-bit Feistel + Cycle-Walking, kiểm tra AuthTag 17-bit & PinHash_8B
│   ├── ble_protocol.h          # Cấu trúc frame nhị phân (Header 4B | IV 16B | Ciphertext | HMAC 16B) & handler lệnh
│   └── hal_interface.h         # Giao diện HAL chuẩn (OLED, RTC, Keypad, Servo, NVS, TRNG) cho tầng trên gọi
│
├── arch/                       # Header phụ thuộc kiến trúc CPU & thư viện lõi (tương đương CMSIS/)
│   └── xtensa_mbedtls.h        # Cấu hình kiến trúc Xtensa LX6 & mapping thư viện mbedTLS (HW AES/SHA trên ESP32 vs SW trên HOST)
│
└── esp32/                      # Header phụ thuộc dòng chip ESP32-WROOM-32 (Platform Layer)
    ├── board_pinout.h          # Ánh xạ chân GPIO vật lý (I2C, Keypad, Servo PWM/MOSFET, Reed, Setup, Buzzer, ADC1)
    └── esp32_hw_defs.h         # Wrapper/include các driver & thanh ghi cấp thấp của ESP-IDF v5.x (i2c_master, ledc, gpio, nimble)
```

## Vai trò chi tiết từng thư mục & file

### 1. `include/common/` (Độc lập phần cứng — dùng cho cả `HOST` và `ESP32`)
- **`platform.h`**: Chứa compile-time switch (`#ifdef HOST` / `#ifdef ESP32`) để định nghĩa macro logging, kiểu dữ liệu chuẩn và điểm vào chương trình mà không làm thay đổi code tầng trên.
- **`lock_config.h`**: Tập trung toàn bộ hằng số cấu hình theo `SPEC.md` (kích thước `W <= 199`, `U <= 32`, `B <= 32`, Audit Log `200` bản ghi; các timeout `120s/30s/15s/10s`; BLE Service/Characteristic UUID; Opcode và mã lỗi).
- **`lock_fsm.h`**: Định nghĩa các trạng thái (`SLEEP`, `INPUT`, `VERIFY`, `UNLOCK`, `LOCKOUT`, `SETUP_PROVISION`, `BLE_SYNC`), sự kiện đầu vào và hàm chuyển trạng thái của khóa.
- **`pin_manager.h`**: Giao diện xác thực Master PIN (6 số) và Offline Time-PIN (9 số: Phase 1 tra cứu `U`/`B`/`W`, Phase 2 quét cửa sổ 24 giờ), xử lý khóa dần `60s -> 300s` và cờ `rtc_trusted`.
- **`storage_manager.h`**: Định nghĩa cấu trúc bản ghi Audit Log 20 byte, `anchor_chain_hash[8B]`, cùng các API quản lý Whitelist `W`, Used One-time `U`, Blacklist `B` và vòng đệm log.
- **`crypto_engine.h`**: Giao diện cho các hàm mật mã cốt lõi: HKDF-SHA256 (`K_ENC`, `K_MAC`, `K_PIN`), BLE Encrypt-then-MAC (`AES-128-CBC` + `HMAC-SHA256` constant-time), PBKDF2-HMAC-SHA256 (`10,000` vòng) và Hash-Chain.
- **`feistel_pin.h`**: Giao diện giải mã 30-bit Balanced Feistel (`15b + 15b`, 6 vòng) với Cycle-Walking, kiểm tra `AuthTag` 17-bit và tính `PinHash_8B`.
- **`ble_protocol.h`**: Định nghĩa cấu trúc gói tin nhị phân BLE (Endianness LE cho wire format), quản lý `Nonce` 16 byte dùng 1 lần (`< 10s`), phân trang log (`6` bản ghi/trang) và điều phối lệnh.
- **`hal_interface.h`**: Hợp đồng giao tiếp phần cứng chuẩn (OLED, DS3231 RTC, Keypad, Servo, Buzzer/LED, Reed Switch, NVS, TRNG) giúp tầng Core & Security gọi thống nhất trên cả `ESP32` lẫn bản mock trên `HOST`.

### 2. `include/arch/` (Phụ thuộc kiến trúc CPU)
- **`xtensa_mbedtls.h`**: Cấu hình các định nghĩa liên quan đến kiến trúc Xtensa LX6 trên ESP32 và ánh xạ cấu hình `mbedTLS` (bật tăng tốc phần cứng HW AES/SHA/TRNG khi build `ESP32`, dùng bản phần mềm khi build `HOST`).

### 3. `include/esp32/` (Phụ thuộc nền tảng phần cứng ESP32-WROOM-32)
- **`board_pinout.h`**: Bảng ánh xạ chân GPIO vật lý đã được kiểm tra tránh bẫy strapping pins và `ADC2`/BLE conflict (I2C SDA/SCL dùng chung cho OLED & RTC, ma trận phím 4×4 + `EXT1`, Servo PWM + MOSFET power cut, Reed Switch, nút Setup, Buzzer/LED, `ADC1` đo pin).
- **`esp32_hw_defs.h`**: Gom các header driver cấp thấp của ESP-IDF v5.x (`driver/i2c_master.h`, `driver/ledc.h`, `driver/gpio.h`, `esp_sleep.h`, `nimble/...`) để chỉ các file HAL trong `src/` sử dụng.
