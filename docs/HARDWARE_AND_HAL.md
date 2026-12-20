# CẬP NHẬT PHẦN CỨNG, SƠ ĐỒ NỐI CHÂN & GIAO DIỆN API HAL (`Smart_Lock`)

Bao gồm: Đặc tả phần cứng, sơ đồ nối chân và giao diện lập trình lớp `sl_hal`
* **Vi điều khiển:** ESP32-WROOM-32 DevKit (cổng **USB Type-C**).
* **Tối giản mạch:** Loại bỏ hoàn toàn **CP2102 rời** và mạch nguồn **HW-131** (lấy nguồn `3.3V_LOGIC` trực tiếp từ chân `3V3` của bo ESP32).
* **Cập nhật ngoại vi:** Thay TTP229 bằng **Keypad ma trận 3×4 (12 phím)**; **bỏ 2 LED Xanh/Đỏ** ; **giữ lại còi chip 5V** làm âm báo phản hồi.

* **Ngân sách GPIO:** Sử dụng **18 / 19 chân GPIO an toàn** 

---

## 2. Bảng phân bổ 19 chân GPIO an toàn (ESP32-WROOM-32)

| Nhóm chức năng | Chân ESP32 | Nối tới linh kiện / Module | Miền nguồn / Pull | Ghi chú kỹ thuật |
| :--- | :--- | :--- | :--- | :--- |
| **Bus I2C** | `GPIO 21` | `SDA` OLED (`0x3C`) + `SDA` DS3231 (`0x68`) | `3.3V_LOGIC` (`4.7kΩ`) | Dùng chung `driver/i2c_master.h` |
| **Bus I2C** | `GPIO 22` | `SCL` OLED (`0x3C`) + `SCL` DS3231 (`0x68`) | `3.3V_LOGIC` (`4.7kΩ`) | Kiểm tra trở kéo sẵn trên `ZS-042` |
| **Đo mức pin** | `GPIO 34` | Điểm giữa cầu phân áp `R1/R2` + tụ `100nF` | Trước `D1` (`BAT+`) | `ADC1_CH6` (không xung đột BLE) |
| **Cảm biến cửa** | `GPIO 35` | Reed Switch / Jumper giả lập cửa | `3.3V_LOGIC` (`10kΩ`) | `Input-only`, cần trở kéo ngoài |
| **Nút cứng** | `GPIO 36 (VP)` | Nút nhấn `Setup` (active LOW) | `3.3V_LOGIC` (`10kΩ`) | `Input-only`, cần trở kéo ngoài |
| **Keypad (Hàng)** | `GPIO 4` | `R1` (`1 2 3`) | Digital / `RTC_GPIO` | Quét Active-HIGH; High-Z khi nghỉ |
| **Keypad (Hàng)** | `GPIO 16` | `R2` (`4 5 6`) | Digital (**non-RTC**) | Dùng `gpio_hold_en()` khi Deep-sleep |
| **Keypad (Hàng)** | `GPIO 17` | `R3` (`7 8 9`) | Digital (**non-RTC**) | Dùng `gpio_hold_en()` khi Deep-sleep |
| **Keypad (Hàng)** | `GPIO 25` | `R4` (`* 0 #`) | Digital / `RTC_GPIO` | Quét Active-HIGH; High-Z khi nghỉ |
| **Keypad (Cột)** | `GPIO 26` | `C1` (`1 4 7 *`) | Pull-down nội (`RTC`) | Ngõ vào đánh thức `EXT1_ANY_HIGH` |
| **Keypad (Cột)** | `GPIO 32` | `C2` (`2 5 8 0`) | Pull-down nội (`RTC`) | Ngõ vào đánh thức `EXT1_ANY_HIGH` |
| **Keypad (Cột)** | `GPIO 33` | `C3` (`3 6 9 #`) | Pull-down nội (`RTC`) | Ngõ vào đánh thức `EXT1_ANY_HIGH` |
| **Cắt nguồn chốt** | `GPIO 19` | Trở `4.7kΩ` → chân `B` (`C1815 #1`) | Kích `IRF9540N` | Kéo `G` lên `VSYS` qua `10kΩ` |
| **Cầu H chốt** | `GPIO 13` | `AIN1` (`TB6612FNG`) | `3.3V_LOGIC` | Điều khiển chiều mở chốt |
| **Cầu H chốt** | `GPIO 14` | `AIN2` (`TB6612FNG`) | `3.3V_LOGIC` | Điều khiển chiều đóng chốt |
| **Cầu H chốt** | `GPIO 18` | `PWMA` (`TB6612FNG`) | `3.3V_LOGIC` | Tốc độ / bật kênh A |
| **Cầu H chốt** | `GPIO 27` | `STBY` (`TB6612FNG`) | `3.3V_LOGIC` | Kéo `HIGH` khi chạy động cơ |
| **Báo hiệu** | `GPIO 23` | Trở `4.7kΩ` → chân `B` (`C1815 #2`) | Còi `(+)` nối `VSYS` | Đã bỏ 2 LED; dùng nhịp bíp báo trạng thái |
| **Dự phòng** | `GPIO 39 (VN)` | **Để trống** | `Input-only` | Dành sẵn cho công tắc hành trình chốt |

---
## 1. Bảng So Sánh Nhanh 3 Phiên Bản Phần Cứng (ESP32-WROOM-32)

*(Tránh hoàn toàn Flash `GPIO 6–11`, UART0 `GPIO 1, 3`, Strapping `GPIO 0, 2, 5, 12, 15` và `ADC2`)*

| Khối chức năng | Bản A — Code `sl_hal` hiện tại (`Sodocha.md`) | Bản B — Đấu nối 18/12 (`3×4` đầy đủ) | Bản C — Báo cáo v4 (`3×4` tinh gọn) |
| :--- | :--- | :--- | :--- |
| **I2C chung (OLED `0x3C` + DS3231 `0x68`)** | `GPIO 21` (SDA), `GPIO 22` (SCL) | `GPIO 21` (SDA), `GPIO 22` (SCL) | `GPIO 21` (SDA), `GPIO 22` (SCL) |
| **Bàn phím** | **TTP229**: `25` (SCL), `26` (SDO) | **Keypad 3×4**: Hàng `4, 16, 17, 25`; Cột `26, 32, 33` | **Keypad 4×4 đấu 3×4 (`PVX83288`)**: Hàng `4, 16, 17, 25`; Cột `26, 32, 33` |
| **Cầu H chốt (`TB6612FNG` + `GA12-N20`)** | `13` (AIN1), `14` (AIN2), `18` (PWMA), `27` (STBY) | `13` (AIN1), `14` (AIN2), `18` (PWMA), `27` (STBY) | `13` (AIN1), `14` (AIN2), `18` (PWMA), `27` (STBY) |
| **Cắt nguồn động cơ (`C1815` + `IRF9540N`)** | `GPIO 19` | `GPIO 19` | *(Đã lược bỏ)* |
| **Còi chip 5V (`C1815`)** | `GPIO 23` | `GPIO 23` | `GPIO 23` |
| **LED Xanh / Đỏ** | `GPIO 16` / `GPIO 17` | *(Đã lược bỏ — dùng OLED + còi)* | *(Đã lược bỏ — dùng OLED + còi)* |
| **Đo mức pin (`ADC1_CH6`)** | `GPIO 34` (cầu `10kΩ/10kΩ` + `100nF`) | `GPIO 34` (cầu `22kΩ/10kΩ` + `100nF`) | *(Đã lược bỏ)* |
| **Cảm biến cửa (`Reed Switch` / Jumper)** | `GPIO 35` (kéo lên `10kΩ`) | `GPIO 35` (kéo lên `10kΩ`) | *(Đã lược bỏ)* |
| **Nút nhấn `Setup` mặt trong** | `GPIO 36 (VP)` (Active LOW, kéo `10kΩ`) | `GPIO 36 (VP)` (Active LOW, kéo `10kΩ`) | `GPIO 36 (VP)` (Active LOW, kéo `10kΩ`) |
| **Nguồn cấp** | 4× Pin đại 6V + Diode `1N5819` + tụ `>=1000µF` | 4× Pin đại 6V + `SS34`/`1N5819` + tụ `>=1000µF` | USB Type-C / 3.3V trên bo ESP32 |
| **Dự phòng** | `GPIO 32, 33, 39` | `GPIO 39 (VN)` (trống) | `GPIO 19, 34, 35, 39` (trống) |

---

## 2. Sơ Đồ Đấu Nối Chi Tiết

### 2.1. Bản A — Đấu nối tương ứng code `sl_hal` hiện tại (`Sodocha.md`)

```text
====================================================================================================
                     [ KHỐI 1: NGUỒN PIN 6V, DIODE 1N5819 & ĐO MỨC PIN ]
====================================================================================================
  [4x Pin Đại (6V)] ──┬──(+)──[ Tụ hóa >=1000µF ]──┬────────────────────────> [6V_MOTOR]
                      │            │               ├──[10kΩ]──┬──[10kΩ]──GND
                      │           GND              │          ├──[100nF]─GND
                      │                            │          └──> [GPIO 34] (Đo áp pin ADC1)
                      │                            └──|>| (1N5819) ──────> [Chân VIN / 5V trên ESP32]
                      └──(-)─────────────────────────────────────────────> [GND CHUNG]

====================================================================================================
                         [ KHỐI 2: VI ĐIỀU KHIỂN ESP32-WROOM-32 (TYPE-C) ]
====================================================================================================
   [GPIO 1 (TX0)] & [GPIO 3 (RX0)] ──> ĐỂ TRỐNG HOÀN TOÀN
   [Chân 3V3 trên ESP32] ──> [3.3V_LOGIC] | [GND] ──> [GND CHUNG]

   --- BUS I2C CHUNG ---                                --- CƠ CẤU CHỐT THANH NGANG ---
   [GPIO 21 (SDA)] ──┬──[4.7kΩ]──> 3.3V_LOGIC           [GPIO 19] ──[4.7kΩ]──> (B) C1815 #1 (E->GND)
                     ├──> OLED (SDA)                                           └──(C)──┬──[10kΩ]──> 6V_MOTOR
                     └──> DS3231 (SDA)                                                 └──> (G) IRF9540N
   [GPIO 22 (SCL)] ──┬──[4.7kΩ]──> 3.3V_LOGIC           (6V_MOTOR) ──> (S) IRF9540N (D) ──> [VM TB6612]
                     ├──> OLED (SCL)                    [GPIO 13] ──> TB6612 (AIN1)
                     └──> DS3231 (SCL)                  [GPIO 14] ──> TB6612 (AIN2)
                                                        [GPIO 18] ──> TB6612 (PWMA)
   --- BÀN PHÍM & NÚT SETUP ---                         [GPIO 27] ──> TB6612 (STBY)
   [GPIO 25] ──> TTP229 (SCL)                           (3.3V_LOGIC) ──> TB6612 (VCC) | [AO1, AO2] <==> [N20]
   [GPIO 26] ──> TTP229 (SDO)
   [GPIO 36] ──┬──[10kΩ]──> 3.3V_LOGIC                  --- TEST CỬA & BÁO HIỆU ---
               └──[Nút Setup]──> GND                    [GPIO 35] ──┬──[10kΩ]──> 3.3V_LOGIC
                                                                    └──[Jumper Test]──> GND *(Cắm=Đóng)*
                                                        [GPIO 23] ──[4.7kΩ]──> (B) C1815 #2 (E->GND)
                                                                               └──(C)──> (-) Còi 5V (+)──> 6V_MOTOR
                                                        [GPIO 16] ──> (+) LED Xanh (-) ──[220Ω..330Ω]──> GND
                                                        [GPIO 17] ──> (+) LED Đỏ   (-) ──[220Ω..330Ω]──> GND
```

### 2.2. Bản B — Đấu nối Keypad ma trận 3×4 (bản ngày 18/12)

```text
====================================================================================================
                  [ KHỐI 1: NGUỒN 6V, DỰ PHÒNG USB-C 5V & ĐO MỨC PIN ]
====================================================================================================
  [4x Pin Đại (6V)] ──(+)─┬──> [R1: 22kΩ*] ──┬──> [GPIO 34] (ADC1_CH6 - Đo áp pin TRƯỚC diode D1)
                          │                  ├──[R2: 10kΩ]──> GND
                          │                  └──[Tụ 100nF]──> GND
                          └──|>| (D1: SS34 / 1N5819) ──> [VSYS / 6V_MOTOR] ──┬─[Tụ >=1000µF]─ GND
                                                                             ├─> [VIN / 5V ESP32]
                                                                             ├─> Chân (S) IRF9540N
                                                                             └─> Cực (+) Còi 5V
  [Chân 3V3 trên ESP32] ──> [3.3V_LOGIC] | [GND Pin + USB-C + GND ESP32] ──> [GND CHUNG]
  (*Dùng R1 = 10kΩ cũ vẫn chạy được nhưng áp pin mới > 2.45V sẽ chạm trần tuyến tính ADC1)

====================================================================================================
         [ KHỐI 3: BUS I2C CHUNG ]                    [ KHỐI 4: KEYPAD 3×4 & NÚT SETUP ]
====================================================================================================
  GPIO 21 (SDA) ──┬──[4.7kΩ*]──> 3.3V_LOGIC           R1 (1 2 3) ──> GPIO 4  (Output / High-Z, RTC)
                  ├──> OLED SSD1306 (SDA)             R2 (4 5 6) ──> GPIO 16 (Output / High-Z, non-RTC)
                  └──> DS3231 RTC   (SDA)             R3 (7 8 9) ──> GPIO 17 (Output / High-Z, non-RTC)
  GPIO 22 (SCL) ──┬──[4.7kΩ*]──> 3.3V_LOGIC           R4 (* 0 #) ──> GPIO 25 (Output / High-Z, RTC)
                  ├──> OLED SSD1306 (SCL)             C1 (1 4 7 *) ─> GPIO 26 (Input pull-down, EXT1)
                  └──> DS3231 RTC   (SCL)             C2 (2 5 8 0) ─> GPIO 32 (Input pull-down, EXT1)
  (*Kiểm tra trở 4.7kΩ kéo sẵn trên bo DS3231 ZS-042) C3 (3 6 9 #) ─> GPIO 33 (Input pull-down, EXT1)
                                                      [GPIO 36 (VP)] ─┬─[10kΩ]─> 3.3V_LOGIC
                                                                      └─[Nút Setup]─> GND CHUNG

====================================================================================================
         [ KHỐI 5: ĐỘNG CƠ N20 & TB6612FNG ]          [ KHỐI 6: CẢM BIẾN CỬA & CÒI BÁO HIỆU ]
====================================================================================================
  GPIO 19 ──[4.7kΩ]──> (B) C1815 #1 (E->GND)          [GPIO 35] ─┬─[10kΩ]─> 3.3V_LOGIC
                       └─(C)──┬─[10kΩ]─> VSYS                    └─[Reed Switch / Jumper]─> GND CHUNG
                              └─> (G) IRF9540N                      *(Cắm Jumper = Cửa Đóng)*
  VSYS ──> (S) IRF9540N (D) ──> [VM TB6612FNG]
  GPIO 13/14/18/27 ──> TB6612 (AIN1/AIN2/PWMA/STBY)   GPIO 23 ──[4.7kΩ]──> (B) C1815 #2 (E->GND)
  TB6612 (VCC) ──> 3.3V_LOGIC | (AO1, AO2) <==> [N20]                      └─(C)─> (-) Còi 5V (+)──> VSYS
```

### 2.3. Lưu ý lắp ráp & an toàn phần cứng
- **Thứ tự chân:** `C1815` (nhìn mặt vát phẳng): **`E – C – B`**; `IRF9540N` (nhìn mặt chữ): **`G – D – S`**.
- **Deep-sleep Keypad 3×4 (khi chuyển sang Bản B/C):** giữ `RTC_PERIPH` bật cho pull-down nội ở `GPIO 26, 32, 33` (`EXT1_ANY_HIGH`); dùng `rtc_gpio_hold_en()` cho `GPIO 4, 25`; dùng `gpio_hold_en()` + `gpio_deep_sleep_hold_en()` cho `GPIO 16, 17`.
- **Chuyển mã nguồn `hal_keypad` (khi nâng cấp từ Bản A → B/C):**
  ```c
  static const gpio_num_t ROW_PINS[4] = { GPIO_NUM_4, GPIO_NUM_16, GPIO_NUM_17, GPIO_NUM_25 };
  static const gpio_num_t COL_PINS[3] = { GPIO_NUM_26, GPIO_NUM_32, GPIO_NUM_33 };
  #define BAT_DIV_R1_OHM 22000.0f // nếu giữ cầu phân áp Bản B
  ```
- **Bỏ 2 LED:** phân biệt trạng thái trên OLED SSD1306 kết hợp nhịp còi chip 5V (1 bíp ngắn = đúng, 2 bíp ngắn = sai, bíp kéo dài = Lockout/Tamper).

---

## 3. Thư Viện Driver ESP-IDF v5.x & Giao Diện API HAL (`sl_hal.h`)

Toàn bộ driver dùng chung **1 handle bus I2C mới (`driver/i2c_master.h`)** có bọc `SemaphoreHandle_t` (Mutex) để bảo vệ truy cập đồng thời giữa FSM (OLED) và BLE (`CMD_SYNC_TIME`).

| Khối ngoại vi | Header / Component ESP-IDF v5.x | Ghi chú kỹ thuật |
| :--- | :--- | :--- |
| **OLED SSD1306 (128×64 I2C)** | `espressif/esp_lcd_ssd1306` + `driver/i2c_master.h` | Font bitmap 8×8 nội bộ, không dùng LVGL |
| **DS3231 RTC (I2C)** | Driver C tự viết + `driver/i2c_master.h` | Đọc/ghi BCD UTC+0, đọc/xóa bit 7 (`OSF`) thanh ghi `0x0F` |
| **Bàn phím** | `driver/gpio.h` + `esp_sleep.h` | `hal_keypad_ttp229.c` (Bản A, 2 dây `EXT0`) hoặc ma trận 3×4 (Bản B/C, `EXT1`) |
| **Chốt cửa (`N20` + `TB6612FNG`)** | `driver/gpio.h` + `driver/ledc.h` + `esp_timer.h` | Đóng/mở theo thời gian hành trình `T_travel`; đưa `STBY` (và `IRF9540N` nếu có) về nghỉ |
| **Còi chip 5V (& LED nếu có)** | `driver/gpio.h` | Kích transistor `C1815` (`GPIO 23`) |
| **Reed Switch / Nút Setup** | `driver/gpio.h` + `esp_timer.h` | Reed debounce `50 ms` (Bản A/B); Setup giữ `3 s` (`Active LOW`) |
| **Đo áp pin** | `esp_adc/adc_oneshot.h` + `esp_adc/adc_cali.h` | `ADC1_CH6` (`GPIO 34`), trả về `mV` có hiệu chuẩn (Bản A/B) |

### Giao diện lập trình bàn giao (`firmware/components/sl_hal/include/sl_hal.h`)
- Khởi tạo: `sl_hal_init(void)`
- Bàn phím & ngủ sâu: `sl_hal_keypad_get_key(void)`, `sl_hal_enter_deep_sleep(void)`
- OLED SSD1306: `sl_hal_oled_clear(void)`, `sl_hal_oled_print_line(uint8_t line, const char *text)`, `sl_hal_oled_show_passkey(uint32_t passkey_6d)`, `sl_hal_oled_show_rtc_error(void)`
- DS3231 RTC: `sl_hal_rtc_get_utc(uint32_t *out_utc)`, `sl_hal_rtc_set_utc(uint32_t new_utc)`, `sl_hal_rtc_is_healthy(void)`
- Chốt cửa: `sl_hal_lock_unlock(void)`, `sl_hal_lock_lock(void)`, `sl_hal_lock_is_unlocked(void)`
- Cảm biến / Pin / Setup / Báo hiệu: `sl_hal_door_is_closed(void)`, `sl_hal_setup_btn_pressed(void)`, `sl_hal_battery_read_mv(void)`, `sl_hal_buzzer_beep(uint16_t duration_ms, uint8_t repeat)`, `sl_hal_led_set(bool green_on, bool red_on)`

*(Chi tiết chữ ký hàm chuẩn xem trực tiếp trong [sl_hal.h](file:///home/haianh/Desktop/HTN/Smart_Lock/firmware/components/sl_hal/include/sl_hal.h).)*
