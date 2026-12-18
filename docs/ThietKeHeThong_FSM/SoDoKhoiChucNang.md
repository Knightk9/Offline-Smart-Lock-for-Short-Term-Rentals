# THIẾT KẾ SƠ ĐỒ KHỐI CHỨC NĂNG & KIẾN TRÚC HỆ THỐNG (`Smart_lock`)

* **Dự án:** Khóa Cửa Thông Minh Ngoại Tuyến cho Lưu Trú Ngắn Hạn (*Offline Smart Lock for Short-Term Rentals*)
* **Phân hệ:** Thiết kế Kiến trúc Chức năng & Tích hợp Hệ thống (Thành viên 3)
* **Mức độ bảo mật:** `RED`
* **Tài liệu tham chiếu:**
  * `SPEC.md` v1.0 (§1–§8) & `quyet_dinh_chot_spec_v1.md` v1.0
  * `docs/PhanCung_ThuVienDriver/DacTaPhanCung_SoDoChan.md`
  * `docs/PhanCung_ThuVienDriver/ThuVienDriver_GiaoTiepAPIHAL.md`
  * `firmware/components/sl_sec/include/` (`sl_types.h`, `sl_crypto.h`, `sl_offline_pin.h`, `sl_ble_proto.h`, `sl_ble_gatt.h`, `sl_storage.h`)
  * `rule.md` (MISRA-C:2004 Subset) & `docs/misra_deviations.md`

---

> **Ghi chú đồng bộ phần cứng thực tế:** Thiết kế dưới đây bám sát cấu hình phần cứng đã chốt tại `DacTaPhanCung_SoDoChan.md` và `ThuVienDriver_GiaoTiepAPIHAL.md` (bàn phím cảm ứng 16 phím **TTP229**, cơ cấu chốt **Động cơ GA12-N20 6V + Cầu H TB6612FNG + MOSFET cắt nguồn IRF9540N/C1815**, cảm biến cửa **Reed Switch MC-38**, nguồn cách ly **6V / 3.3V**), đồng thời ánh xạ PlatformIO IDEtrực tiếp tới bộ API firmware `sl_sec` đã triển khai.

---

## 1. Sơ Đồ Khối Chức Năng Tổng Thể Hệ Thống

Sơ đồ dưới đây biểu diễn toàn bộ các khối chức năng từ ứng dụng di động chủ nhà (Flutter Owner App), kênh truyền BLE hai lớp bảo mật, vi điều khiển trung tâm ESP32-WROOM-32, cho đến các khối ngoại vi, cơ cấu chấp hành và hệ thống nguồn cách ly.

```mermaid
flowchart TB
    subgraph EXT["Môi trường bên ngoài (Ngoài vùng tin cậy)"]
        USER["Khách / Chủ nhà\n(Nhập PIN 6 số hoặc 9 số + #)"]
        APP["Flutter Owner App\n(BLE Client + Feistel Generator\n+ Hash-Chain Verifier)"]
        USB["Cổng nguồn khẩn cấp\nUSB-C 5V (Diode 1N5819)"]
        MECH["Chìa cơ dự phòng\n(Mở cơ khí khẩn cấp)"]
    end

    subgraph PWR["Khối Nguồn Cách Ly 2 Nhánh"]
        BAT["Bộ nguồn Pin 6V\n(4x Pin 1.5V + Tụ >= 1000 uF)"]
        LDO["Ổn áp tuyến tính 3.3V\n(AMS1117-3.3 / HT7333)"]
        MOSFET["Mạch cắt nguồn High-Side\n(C1815 + P-MOSFET IRF9540N)"]
        ADC_DIV["Cầu phân áp 10k / 10k\n+ Tụ lọc 100 nF"]
    end

    subgraph TB["RANH GIỚI TIN CẬY PHẦN CỨNG (Mặt trong cửa — Trust Boundary)"]
        subgraph MCU["ESP32-WROOM-32 (ESP-IDF v5.x + NimBLE + mbedTLS)"]
            FSM["Lớp 4: Core FSM & Điều phối\n(7 Trạng thái, Auto-Relock 5s,\nGiám sát RTC_TAMPER)"]
            SEC["Lớp 3: Bảo mật & Giao thức (sl_sec)\n(sl_crypto, sl_offline_pin,\nsl_ble_proto, sl_ble_gatt)"]
            STOR["Lớp 2: Lưu trữ Bền vững (sl_storage)\n(NVS Flash: Seed, PBKDF2, W/U/B,\nAudit Log 200x20B, RTC State)"]
            HAL["Lớp 1: Trừu tượng Phần cứng (sl_hal)\n(I2C Master, TTP229, Motor PWM,\nReed, Setup Btn, ADC1, OLED/Buzzer)"]
        end

        subgraph SENS["Khối Nhập liệu, Cảm biến & Thời gian thực"]
            KEYPAD["Bàn phím cảm ứng TTP229\n(16 phím — GPIO 25/26, Wakeup)"]
            RTC["Đồng hồ thực DS3231\n(I2C GPIO 21/22 + Pin CR2032\n+ Cờ OSF chống tamper)"]
            REED["Cảm biến cửa Reed MC-38\n(GPIO 35 — Debounce 50 ms)"]
            SETUP_BTN["Nút cứng Setup mặt trong\n(GPIO 36/VP — Giữ 3s)"]
        end

        subgraph ACT["Khối Hiển thị, Cảnh báo & Chấp hành"]
            OLED["Màn hình OLED SSD1306\n(128x64 — Chung Bus I2C 21/22)"]
            IND["Còi chip 5V (C1815 — GPIO 23)\nLED Xanh (GPIO 16) / Đỏ (GPIO 17)"]
            HBRIDGE["Cầu H TB6612FNG\n(GPIO 13, 14, 18, 27)"]
            MOTOR["Động cơ chốt GA12-N20 6V\n(Đóng / Mở chốt cửa)"]
        end
    end

    %% Kết nối nguồn
    USB --> BAT
    BAT --> LDO
    BAT --> MOSFET
    BAT --> ADC_DIV
    LDO --> MCU
    LDO --> RTC
    LDO --> OLED
    MOSFET --> HBRIDGE

    %% Kết nối tương tác người dùng & BLE
    USER -->|"Chạm phím"| KEYPAD
    APP <-->|"BLE 4.2 LE SC + Passkey\n+ EtM (AES-CBC + HMAC)"| SEC

    %% Kết nối bên trong ESP32
    FSM <--> SEC
    FSM <--> STOR
    FSM <--> HAL
    SEC <--> STOR

    %% Kết nối HAL với ngoại vi
    KEYPAD -->|"SCL/SDO + EXT0/EXT1"| HAL
    RTC <-->|"I2C Master (0x68)"| HAL
    REED -->|"Mức logic cửa"| HAL
    SETUP_BTN -->|"Active LOW"| HAL
    ADC_DIV -->|"ADC1_CH6 (GPIO 34)"| HAL

    HAL -->|"I2C Master (0x3C)"| OLED
    HAL -->|"GPIO / PWM"| IND
    HAL -->|"GPIO 19 (HIGH/LOW)"| MOSFET
    HAL -->|"AIN1/AIN2/PWMA/STBY"| HBRIDGE
    HBRIDGE --> MOTOR
    MECH -.->|"Tác động cơ khí trực tiếp"| MOTOR
```

---

## 2. Kiến Trúc Phần Mềm 4 Lớp Trong Firmware ESP32

Firmware trên ESP32-WROOM-32 được phân tách nghiêm ngặt thành **4 lớp độc lập** nhằm cô lập dữ liệu mật mã (`Master_Seed`, `K_ENC`, `K_MAC`, `K_PIN`), tuân thủ MISRA-C (không cấp phát động, không vòng phụ thuộc chéo) và cho phép kiểm thử đơn vị lớp bảo mật trên máy chủ (`PLATFORM=HOST`).

```mermaid
flowchart TB
    subgraph L4["Lớp 4: Ứng dụng & Máy trạng thái (sl_core / main — Thành viên 3)"]
        M_MAIN["app_main() & Vòng lặp sự kiện"]
        M_FSM["lock_fsm\n(7 Trạng thái: SLEEP, INPUT, VERIFY,\nUNLOCK, LOCKOUT, SETUP_PROVISION, BLE_SYNC)"]
        M_TMR["Bộ định thời phần mềm\n(Input Timeout 10s, Auto-Relock 5s,\nBLE Adv 30s, RTC Watermark 1h)"]
        M_RTC_GUARD["Kiểm tra RTC_TAMPER 3 bước\n(I2C + OSF + Monotonic Watermark)"]
    end

    subgraph L3["Lớp 3: Bảo mật, Mật mã & Giao thức BLE (sl_sec — Thành viên 4)"]
        M_PIN["sl_offline_pin\n(Pha 1 B->U->W, Pha 2 Feistel 24h,\nMaster PIN PBKDF2, Lockout 60s/300s)"]
        M_PROTO["sl_ble_proto\n(9 Opcode, Nonce 16B <10s, EtM,\nChunking 2B, sl_audit_log_append)"]
        M_GATT["sl_ble_gatt\n(NimBLE Server, LE SC + Passkey,\nENC_MITM, Max Bonds = 1)"]
        M_CRYPTO["sl_crypto\n(HKDF-SHA256, AES-128-CBC, HMAC-SHA256,\nPBKDF2 10k, HW TRNG, CT-Equal)"]
    end

    subgraph L2["Lớp 2: Trừu tượng Lưu trữ (sl_storage — Thành viên 3 & 4)"]
        M_ST_IF["sl_storage_if_t (Vtable Giao diện)"]
        M_NVS["sl_storage_nvs (ESP32 NVS Flash)\nMaster_Seed | Master PIN | RTC State\nAnchor Hash | Log 200x20B | W(199) | U(32) | B(32)"]
    end

    subgraph L1["Lớp 1: Lớp Trừu tượng Phần cứng HAL (sl_hal.h — Thành viên 1)"]
        M_HAL_IO["sl_hal_keypad / sl_hal_enter_deep_sleep\nsl_hal_door_is_closed / sl_hal_setup_btn_pressed"]
        M_HAL_I2C["Bus I2C Master dùng chung (driver/i2c_master.h)\nsl_hal_oled_* (SSD1306) & sl_hal_rtc_* (DS3231)"]
        M_HAL_ACT["sl_hal_lock_unlock / sl_hal_lock_lock\nsl_hal_buzzer_beep / sl_hal_led_set / sl_hal_battery_read_mv"]
    end

    M_MAIN --> M_FSM
    M_FSM <--> M_TMR
    M_FSM <--> M_RTC_GUARD

    M_FSM --> M_PIN
    M_FSM <--> M_PROTO
    M_FSM <--> M_GATT
    M_GATT <--> M_PROTO
    M_PIN --> M_CRYPTO
    M_PROTO --> M_CRYPTO

    M_PIN --> M_ST_IF
    M_PROTO --> M_ST_IF
    M_RTC_GUARD --> M_ST_IF
    M_FSM --> M_ST_IF
    M_ST_IF --> M_NVS

    M_FSM --> M_HAL_IO
    M_FSM --> M_HAL_I2C
    M_FSM --> M_HAL_ACT
    M_RTC_GUARD --> M_HAL_I2C
    M_GATT -->|"Passkey Callback"| M_HAL_I2C
```

---

## 3. Đặc Tả Chi Tiết Từng Khối Chức Năng

### 3.1 Nhóm Khối Phần Cứng & HAL (Lớp 1 — `sl_hal.h`)

|     STT     | Khối chức năng                             | Phần cứng & Chân GPIO                                                                                  | Đầu vào / Đầu ra                                                                                                                                                                    | Giao diện API (`sl_hal.h`)                                                                                           | Yêu cầu kỹ thuật & Bảo vệ                                                                                                                           |
| :----------: | :-------------------------------------------- | :-------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **H1** | **Nguồn cách ly 2 nhánh & Đo pin**  | Pin 6V (4×1.5V) + tụ $\ge 1000\,\mu\text{F}$; USB-C 5V + 1N5819; LDO 3.3V; `GPIO 34` (`ADC1_CH6`) | **Vào:** Điện áp pin qua cầu phân áp 1/2.**Ra:** Nguồn 3.3V sạch (MCU/RTC/OLED), nguồn 6V động lực, `batt_mv` (`uint16_t`).                                 | `sl_hal_battery_read_mv()`                                                                                            | Dùng riêng `ADC1` (không dùng `ADC2` tránh xung đột BLE); tụ lọc 100 nF chống nhiễu ADC.                                                   |
| **H2** | **Bàn phím cảm ứng & Đánh thức** | TTP229 (16 phím, jumper `TP2`); `GPIO 25` (SCL), `GPIO 26` (SDO — RTC GPIO)                       | **Vào:** Tín hiệu chạm phím từ người dùng.**Ra:** Ký tự `'0'..'9'`, `'*'`, `'#'` hoặc xung đánh thức `EXT0`/`EXT1`.                                 | `sl_hal_keypad_get_key()`, `sl_hal_enter_deep_sleep()`                                                              | Quét non-blocking 2 dây (~60 LOC), không dùng thư viện ngoài để tối ưu dòng ngủ sâu.                                                        |
| **H3** | **Đồng hồ thời gian thực (RTC)**   | DS3231 (pin dự phòng CR2032); Bus I2C chung `GPIO 21` (SDA), `GPIO 22` (SCL)                        | **Vào:** Lệnh đọc giờ hoặc đồng bộ UTC mới.**Ra:** `unix_utc` (UTC+0), trạng thái I2C ACK và cờ `OSF` (bit 7 thanh ghi `0x0F`).                          | `sl_hal_rtc_get_utc()`, `sl_hal_rtc_set_utc()`, `sl_hal_rtc_is_healthy()`                                         | Chia sẻ chung handle `driver/i2c_master.h` với OLED; lỗi I2C hoặc `OSF == 1` phải trả mã lỗi ngay để kích hoạt `RTC_TAMPER`.            |
| **H4** | **Hiển thị OLED**                     | SSD1306 128×64 I2C; Bus I2C chung `GPIO 21/22`                                                         | **Vào:** Chuỗi văn bản 3 dòng, Passkey 6 số, cờ lỗi RTC.**Ra:** Giao diện trạng thái, dấu `*` che PIN, Passkey ghép nối, cảnh báo `RTC ERR - SYNC BLE`.  | `sl_hal_oled_clear()`, `sl_hal_oled_print_line()`, `sl_hal_oled_show_passkey()`, `sl_hal_oled_show_rtc_error()` | Dùng `espressif/esp_lcd_ssd1306` với font bitmap 8×8 nội bộ (không dùng LVGL để giữ RAM cho NimBLE).                                          |
| **H5** | **Cơ cấu chốt cửa & Cắt nguồn**   | C1815 + P-MOSFET IRF9540N (`GPIO 19`); TB6612FNG (`GPIO 13, 14, 18, 27`); Động cơ GA12-N20 6V      | **Vào:** Lệnh mở chốt / đóng chốt.**Ra:** Hành trình rút/đẩy chốt cơ khí; trạng thái chốt `is_unlocked`.                                                 | `sl_hal_lock_unlock()`, `sl_hal_lock_lock()`, `sl_hal_lock_is_unlocked()`                                         | Chỉ bật MOSFET (`GPIO 19 = HIGH`) và `STBY` trong thời gian hành trình; cắt nguồn ngay sau khi xong để dòng giữ = `0 mA`.               |
| **H6** | **Cảm biến cửa & Nút Setup**        | Reed Switch MC-38 (`GPIO 35`); Tactile Switch Setup mặt trong (`GPIO 36/VP`)                         | **Vào:** Từ trường khung cửa / thao tác nhấn nút mặt trong.**Ra:** `door_closed` (đã lọc nhiễu), `setup_pressed` (`Active LOW`).                          | `sl_hal_door_is_closed()`, `sl_hal_setup_btn_pressed()`                                                             | Hai chân input-only bắt buộc có trở kéo lên ngoài 10 kΩ; Reed Switch lọc debounce cố định `50 ms`; nút Setup cần giữ liên tục `3s`. |
| **H7** | **Phản hồi Âm thanh & Đèn báo**   | Còi 5V + C1815 (`GPIO 23`); LED Xanh (`GPIO 16`), LED Đỏ (`GPIO 17`)                             | **Vào:** Mẫu bíp (`duration_ms`, `repeat`) và cờ bật/tắt LED.**Ra:** Âm báo phím, xác nhận mở cửa, báo lỗi, còi hú `LOCKOUT` / `DOOR_FORCED_OPEN`. | `sl_hal_buzzer_beep()`, `sl_hal_led_set()`                                                                          | Còi 5V tách dòng kích qua transistor C1815 tránh quá tải dòng GPIO ESP32.                                                                         |

---

### 3.2 Nhóm Khối Bảo Mật, Lưu Trữ & Giao Thức (Lớp 2 & Lớp 3 — `sl_sec`)

|     STT     | Khối chức năng                                  | Module Firmware                             | Chức năng cốt lõi                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | API chính giao tiếp với FSM                                                                                                                                                                                             |
| :----------: | :------------------------------------------------- | :------------------------------------------ | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **S1** | **Động cơ Mật mã (Crypto Engine)**      | `sl_crypto.c` / `sl_crypto.h`           | Dẫn xuất 3 khóa độc lập `K_ENC (16B)`, `K_MAC (32B)`, `K_PIN (32B)` bằng HKDF-SHA256 từ `Master_Seed (32B)` và `salt = uint32_BE(device_id)`; sinh số ngẫu nhiên HW TRNG; mã hóa/xác thực Encrypt-then-MAC (`AES-128-CBC + HMAC-SHA256`); băm Master PIN (`PBKDF2-HMAC-SHA256`, 10.000 vòng); so sánh hằng thời gian và xóa RAM nhạy cảm.                                                                                                                                                                                                                                                                                  | `sl_crypto_derive_keys()`, `sl_crypto_random_bytes()`, `sl_crypto_etm_encrypt()`, `sl_crypto_etm_decrypt()`, `sl_crypto_pbkdf2_sha256()`, `sl_crypto_ct_equal()`                                               |
| **S2** | **Xác thực Offline Time-PIN & Master PIN** | `sl_offline_pin.c` / `sl_offline_pin.h` | - **Master PIN (6 số):** Kiểm tra PBKDF2 hằng thời gian, luôn hoạt động kể cả khi `rtc_trusted == false`.- **Offline Time-PIN (9 số):** Tính `PinHash_8B`, kiểm tra **Pha 1** trên NVS theo thứ tự `B (Blacklist) -> U (Used OTP) -> W (Whitelist)` (< 1 ms); nếu chưa kích hoạt và `rtc_trusted == true`, chạy **Pha 2** giải mã thử Feistel 30-bit 6 vòng + Cycle-Walking trong cửa sổ lùi 24 giờ (`delta = 0..23`, hỗ trợ `delta = -1` khi phút $\ge 58$).- **Chống Brute-Force:** Quản lý bộ đếm sai liên tiếp và khóa lũy tiến `60s -> 300s` sau mỗi 5 lần sai. | `sl_pin_init()`, `sl_pin_verify()`, `sl_master_pin_verify()`, `sl_pin_revoke()`, `sl_pin_reset_lockout()`, `sl_pin_deinit()`                                                                                   |
| **S3** | **Giao thức BLE Ứng dụng & Audit Log**    | `sl_ble_proto.c` / `sl_ble_proto.h`     | Đóng/mở khung BLE v1.0 (Header 4B + IV 16B + Ciphertext + HMAC 16B), chống phát lại bằng `Nonce 16B` dùng 1 lần (`< 10s`), hỗ trợ Fallback Chunking 2 byte khi `MTU < 185B`, giới hạn 3 lần sai HMAC liên tiếp (`ERR_RATE_LIMITED`), phân phối 9 Opcode qua bảng callback `sl_ble_callbacks_t`, và ghi nhật ký chuỗi băm 20B (`sl_audit_log_append`).                                                                                                                                                                                                                                                                         | `sl_ble_init()`, `sl_ble_on_connect()`, `sl_ble_on_disconnect()`, `sl_ble_on_mtu_changed()`, `sl_ble_on_rx_chunk()`, `sl_ble_set_runtime_state()`, `sl_ble_set_provision_state()`, `sl_audit_log_append()` |
| **S4** | **GATT Server & Quản lý Bonding**          | `sl_ble_gatt.c` / `sl_ble_gatt.h`       | Khởi tạo ngăn xếp NimBLE (`LE SC` + 6-digit Passkey trên OLED + `ENC_MITM`, `Max Bonds = 1`), công bố dịch vụ Tunnel GATT (`RX_CMD` / `TX_RESP`) cùng Manufacturer Data `0xFFFF \|\| StateFlag` (`0x00` Setup / `0x01` Normal), xóa toàn bộ bond khi `CMD_UNPAIR`.                                                                                                                                                                                                                                                                                                                                                                   | `sl_ble_gatt_init()`, `sl_ble_gatt_send_notify()`, `sl_ble_gatt_clear_bonds()`                                                                                                                                       |
| **S5** | **Lưu trữ Bền vững (NVS Storage)**       | `sl_storage_nvs.c` / `sl_storage.h`     | Hiện thực bảng hàm `sl_storage_if_t` trên NVS Flash: lưu `Master_Seed`, `device_id`, `salt + hash` Master PIN, `last_valid_utc` & `rtc_trusted`, `anchor_chain_hash[8B]`, vòng đệm Audit Log (`200 x 20B`), Whitelist `W` (`199 x 16B`), Used OTP `U` (`32 x 12B`), Blacklist `B` (`32 x 12B`). Không bao giờ lưu bản rõ PIN.                                                                                                                                                                                                                                                                                           | `sl_storage_esp_nvs_get()` và 22 hàm thành viên của `sl_storage_if_t`                                                                                                                                             |

---

### 3.3 Khối Điều Phối Trung Tâm — Core FSM (Lớp 4 — Thành viên 3)

| Khối con                                      | Trách nhiệm chính                                                                                                                                                                                                                                                                                                                                  | Dữ liệu sở hữu (Cấp phát tĩnh)                                                 |
| :--------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------ |
| **Bộ điều khiển FSM (`lock_fsm`)** | Quản lý vòng đời khóa qua 7 trạng thái chốt cứng, chuyển trạng thái tất định theo sự kiện (phím bấm, BLE, cảm biến cửa, nút Setup, timer) và luôn fail-safe ở nhánh `default:`.                                                                                                                                         | `current_state`, `prev_state`, `provisioned`, `ble_connected`, `adv_active` |
| **Bộ đệm & Phân luồng PIN**         | Thu nhận phím từ `sl_hal_keypad_get_key()` tối đa `9` chữ số, hỗ trợ `*` xóa bộ đệm, `#` xác nhận, tự động hủy sau `10s` không thao tác; phân luồng rạch ròi `6 chữ số + #` (Master PIN) và `9 chữ số + #` (Offline PIN); xóa sạch buffer PIN bằng `mbedtls_platform_zeroize()` ngay sau `VERIFY`. | `pin_buf[10]`, `pin_len`, `last_key_ms`                                         |
| **Giám sát `RTC_TAMPER` 3 bước**   | Chạy khi khởi động (`BOOT`), trước mỗi lần vào `VERIFY` và định kỳ mỗi 1 giờ khi hoạt động: kiểm tra I2C ACK, cờ `OSF`, đối chiếu `now_utc` với `last_valid_utc`, ngưỡng `SL_RTC_MIN_VALID_UTC (2026-01-01)` và ngưỡng nhảy tương lai `SL_RTC_MAX_FUTURE_JUMP_SEC (365 ngày)`.                         | `rtc_trusted`, `last_valid_utc`, `last_watermark_ms`                            |
| **Bộ điều khiển Cửa & Auto-Relock** | Kích hoạt `sl_hal_lock_unlock()`, giám sát `sl_hal_door_is_closed()`, kích hoạt bộ đếm `5 giây` kể từ khi cửa đóng kín rồi gọi `sl_hal_lock_lock()`. Khi khóa đang đóng chốt mà Reed Switch báo cửa mở bất thường -> ghi sự kiện `0x09 (DOOR_FORCED_OPEN)` và hú còi cảnh báo.                         | `bolt_unlocked`, `relock_timer_start_ms`, `door_opened_since_unlock`            |
| **Cầu nối Callback BLE**               | Gắn toàn bộ 7 callback ứng dụng trong `sl_ble_callbacks_t` (`on_provision_confirm`, `on_sync_time`, `on_unlock`, `on_get_logs`, `on_change_master_pin`, `on_blacklist_pin`, `on_unpair`) với FSM và HAL; cập nhật telemetry liên tục qua `sl_ble_set_runtime_state()`.                                                   | `sl_ble_ctx_t`, `sl_pin_ctx_t`, `sl_keyset_t`                                   |

---

## 4. Luồng Dữ Liệu Chính Trong Hệ Thống (Data Flow)

### 4.1 Luồng Mở Khóa Ngoại Tuyến Bằng Bàn Phím (Offline PIN Flow)

```mermaid
flowchart LR
    A["Khách chạm phím\nTTP229 (GPIO 26)"] -->|"Đánh thức MCU"| B["FSM: INPUT\nThu thập phím + OLED '*'"]
    B -->|"Nhấn '#'"| C["Kiểm tra RTC_TAMPER\n(DS3231 + Watermark NVS)"]
    C --> D{"Độ dài PIN?"}
    D -->|"6 chữ số"| E["sl_master_pin_verify()\nPBKDF2 10.000 vòng"]
    D -->|"9 chữ số"| F["sl_pin_verify()\nPha 1: B -> U -> W\nPha 2: Feistel 24h (nếu RTC OK)"]
    D -->|"Khác 6 và 9"| G["Từ chối ngay\nTăng biến đếm lỗi"]
    E -->|"SL_OK"| H["FSM: UNLOCK\nMở chốt N20 + Ghi Log 0x03\n+ Auto-Relock 5s"]
    F -->|"SL_OK"| I["FSM: UNLOCK\nMở chốt N20 + Ghi Log 0x02\n+ Cập nhật W/U + Auto-Relock 5s"]
    E -->|"Lỗi"| J["Ghi Log 0x04\nKiểm tra Lockout 60s/300s"]
    F -->|"Lỗi / Tamper"| J
    G --> J
    J -->|"Đạt 5 lần sai"| K["FSM: LOCKOUT\nCòi báo + Ghi Log 0x05"]
```

### 4.2 Luồng Quản Trị & Đồng Bộ Chủ Nhà Qua BLE (Owner BLE Flow)

```mermaid
flowchart LR
    APP["Flutter Owner App"] -->|"1. Kết nối LE SC\n+ Nhập Passkey OLED"| GATT["sl_ble_gatt (NimBLE)\nENC_MITM, Max Bonds = 1"]
    GATT -->|"2. CMD_HELLO (0x10)"| PROTO["sl_ble_proto"]
    PROTO -->|"3. RESP_NONCE (0x90)\nNonce 16B + State + RTC + Anchor"| APP
    APP -->|"4. Lệnh Mode B\nHeader || IV || CT || HMAC"| PROTO
    PROTO -->|"5. Verify Nonce + HMAC\n(Constant-time) -> Decrypt"| CB{"Dispatch Opcode"}
    CB -->|"0x20 UNLOCK"| U["on_unlock() -> FSM: UNLOCK\n+ Log 0x01 + Reset Lockout"]
    CB -->|"0x21 SYNC_TIME"| T["on_sync_time() -> DS3231\nXóa OSF + rtc_trusted = true"]
    CB -->|"0x22 GET_LOGS"| L["on_get_logs() -> 6 bản ghi/trang\n(164B < 182B MTU)"]
    CB -->|"0x23 CHANGE_PIN"| P["on_change_master_pin()\nPBKDF2 -> NVS"]
    CB -->|"0x24 BLACKLIST"| B["on_blacklist_pin()\nThêm vào B + Log 0x07"]
    CB -->|"0x30 UNPAIR"| X["Gửi RESP_OK -> Trễ 150-200ms\n-> Wipe NVS + Xóa Bond"]
```

---

## 5. Ranh Giới Tin Cậy & Ràng Buộc An Toàn Thiết Kế

1. **Ranh giới tin cậy (Trust Boundary):** Mọi thao tác tính khóa (`HKDF`), xác minh `PIN`, xác minh `Nonce`/`HMAC`, kiểm tra `RTC_TAMPER` và ra quyết định mở chốt thực thi **100% nội bộ bên trong ESP32**. Cổng UART/Serial (`CP2102`) tuyệt đối không tiếp nhận lệnh mở khóa plaintext.
2. **Bảo vệ dữ liệu nhạy cảm trên RAM & NVS:**
   * Không lưu bản rõ bất kỳ Offline PIN hay Master PIN nào trên NVS (chỉ lưu `PinHash_8B` và `PBKDF2` digest 32B).
   * Mọi buffer tạm chứa phím nhập (`pin_buf`), `Master_Seed`, khóa phiên `K_T` phải được xóa sạch bằng `mbedtls_platform_zeroize()` ngay trước khi thoát trạng thái `VERIFY` hoặc `SETUP_PROVISION`.
3. **Tính tất định bộ nhớ (MISRA-C Rule 20.4 & 16.2):** Toàn bộ ngữ cảnh (`lock_fsm_ctx_t`, `sl_pin_ctx_t`, `sl_ble_ctx_t`, các bảng `W`/`U`/`B`/Log) được cấp phát tĩnh hoàn toàn ở thời điểm biên dịch, không gọi `malloc()`/`free()` và không dùng đệ quy.
4. **An toàn phần cứng nguồn điện:** Nhánh động cơ 6V cách ly hoàn toàn với nhánh điều khiển 3.3V và được cắt cứng bằng `IRF9540N` khi chốt đứng yên, đảm bảo chống sụt áp reset ESP32 (Brownout) và loại bỏ dòng rò tĩnh khi vào `SLEEP`.
