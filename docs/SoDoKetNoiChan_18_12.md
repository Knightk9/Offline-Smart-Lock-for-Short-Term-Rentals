# Hướng dẫn Lắp ráp Phần cứng & Sơ đồ Nối chân (Bản chốt Keypad 3×4)

Tài liệu này cập nhật toàn bộ phần cứng và sơ đồ đấu nối cho mô hình **Khóa cửa thông minh Offline (`Smart_lock`)** theo cấu hình mới 18.12:
* **Vi điều khiển:** ESP32-WROOM-32 DevKit (cổng **USB Type-C**).
* **Tối giản mạch:** Loại bỏ hoàn toàn **CP2102 rời** và mạch nguồn **HW-131** (lấy nguồn `3.3V_LOGIC` trực tiếp từ chân `3V3` của bo ESP32).
* **Cập nhật ngoại vi:** Thay TTP229 bằng **Keypad ma trận 3×4 (12 phím)**; **bỏ 2 LED Xanh/Đỏ** (`GPIO 16, 17` được giải phóng để dùng cho hàng bàn phím); **giữ lại còi chip 5V** làm âm báo phản hồi.

* **Ngân sách GPIO:** Sử dụng đúng **18 / 19 chân GPIO an toàn** (dư `GPIO 39`), **để trống hoàn toàn `UART0` (`GPIO 1, 3`) và `GPIO 5`**.

---

## 1. Sơ đồ khối & Đấu nối tổng quát

```text
====================================================================================================
                  [ KHỐI 1: NGUỒN 6V, DỰ PHÒNG USB-C 5V (OR-ING) & ĐO MỨC PIN ]
====================================================================================================
  [4x Pin Đại (6V)] ──(+)─┬──> [R1: 22kΩ*] ──┬──> [GPIO 34] (ADC1_CH6 - Đo áp pin TRƯỚC diode D1)
                          │                  ├──[R2: 10kΩ]──> GND
                          │                  └──[Tụ 100nF]──> GND
                          └──|>| (D1: SS34 / 1N5819) ──┐
                                                       │
                                                       ├──> [VSYS / 6V_MOTOR] ──┬─[Tụ >=1000µF]─ GND
                                                                                ├─> [VIN / 5V ESP32]
                                                                                ├─> Chân (S) IRF9540N
                                                                                └─> Cực (+) Còi 5V
                                   

  [Chân 3V3 trên ESP32] ──> [3.3V_LOGIC] (Cột + dải trái: OLED, DS3231, TB6612 VCC, các trở kéo lên)
  [GND Pin + USB-C + 2 chân GND ESP32] ──> [GND CHUNG] 
  (*Lưu ý: Dùng R1 = 10kΩ cũ vẫn chạy được nhưng áp pin mới > 2.45V sẽ chạm trần tuyến tính ADC1)

====================================================================================================
                        [ KHỐI 2: VI ĐIỀU KHIỂN ESP32-WROOM-32 (TYPE-C) ]
====================================================================================================
  [Cổng USB Type-C trên bo] <==> Đặt ở MẶT TRONG cửa để nạp firmware ESP-IDF & debug Serial
  [GPIO 1 (TX0)], [GPIO 3 (RX0)], [GPIO 5], [GPIO 39 (VN)] ──> ĐỂ TRỐNG HOÀN TOÀN

====================================================================================================
         [ KHỐI 3: BUS I2C CHUNG ]                    [ KHỐI 4: KEYPAD 3×4 & NÚT SETUP ]
====================================================================================================
  GPIO 21 (SDA) ──┬──[4.7kΩ*]──> 3.3V_LOGIC           R1 (1 2 3) ──> GPIO 4  (Output / High-Z)
                  ├──> OLED SSD1306 (SDA)             R2 (4 5 6) ──> GPIO 16 (Output / High-Z)
                  └──> DS3231 RTC   (SDA)             R3 (7 8 9) ──> GPIO 17 (Output / High-Z)
  GPIO 22 (SCL) ──┬──[4.7kΩ*]──> 3.3V_LOGIC           R4 (* 0 #) ──> GPIO 25 (Output / High-Z)
                  ├──> OLED SSD1306 (SCL)             C1 (1 4 7 *) ─> GPIO 26 (Input pull-down, EXT1)
                  └──> DS3231 RTC   (SCL)             C2 (2 5 8 0) ─> GPIO 32 (Input pull-down, EXT1)
  OLED (VCC) & DS3231 (VCC) ──> 3.3V_LOGIC            C3 (3 6 9 #) ─> GPIO 33 (Input pull-down, EXT1)
  (*Trở 4.7kΩ sẵn trên bo DS3231 ZS-042)
                                                      [GPIO 36 (VP)] ─┬─[10kΩ]─> 3.3V_LOGIC
                                                                      └─[Nút Setup]─> GND CHUNG

====================================================================================================
         [ KHỐI 5: ĐỘNG CƠ N20 & TB6612FNG ]          [ KHỐI 6: CẢM BIẾN CỬA & CÒI BÁO HIỆU ]
====================================================================================================
  GPIO 19 ──[4.7kΩ]──> (B) C1815 #1 (E->GND)          [GPIO 35] ─┬─[10kΩ]─> 3.3V_LOGIC
                       └─(C)──┬─[10kΩ]─> VSYS                    └─[Reed Switch / Jumper]─> GND CHUNG
                              └─> (G) IRF9540N                      *(Cắm Jumper = Cửa Đóng)*
  VSYS ──> (S) IRF9540N (D) ──> [VM TB6612FNG]
  GPIO 13 ──> TB6612 (AIN1)                           GPIO 23 ──[4.7kΩ]──> (B) C1815 #2 (E->GND)
  GPIO 14 ──> TB6612 (AIN2)                                                └─(C)─> (-) Còi chip 5V
  GPIO 18 ──> TB6612 (PWMA)                                                        (+) Còi ──> VSYS
  GPIO 27 ──> TB6612 (STBY)                           *(Đã lược bỏ 2 LED Xanh/Đỏ ở GPIO 16, 17)*
  TB6612 (VCC) ──> 3.3V_LOGIC | (AO1, AO2) <==> [Động cơ GA12-N20]
====================================================================================================
```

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

## 3. Lưu ý lắp ráp & An toàn phần cứng

1. **Cách nhận diện chân nguồn `3V3` trên ESP32 DevKit:**
   * **Bo 30 chân:** Chân `3V3` nằm ở góc dưới bên phải (sát cổng USB), `VIN` ở góc dưới bên trái.
2. **Thứ tự chân transistor & MOSFET:**
   * **`C1815`** (nhìn mặt vát phẳng): trái sang phải là **`E – C – B`**.
   * **`IRF9540N`** (nhìn mặt chữ): trái sang phải là **`G – D – S`**.
3. **Cập nhật mã nguồn HAL tương ứng (`hal_keypad.c`):**
   * Mảng chân mới:
     ```c
     static const gpio_num_t ROW_PINS[4] = { GPIO_NUM_4, GPIO_NUM_16, GPIO_NUM_17, GPIO_NUM_25 };
     static const gpio_num_t COL_PINS[3] = { GPIO_NUM_26, GPIO_NUM_32, GPIO_NUM_33 };
     ```
    * Cập nhật giá trị điện trở R1:
    ```c
    #define BAT_DIV_R1_OHM   22000.0f
    ```
   * Khi vào **Deep-sleep**, giữ `RTC_PERIPH` bật cho pull-down nội ở 3 cột `26, 32, 33` (`EXT1_ANY_HIGH`); dùng `rtc_gpio_hold_en()` cho `GPIO 4, 25` và dùng `gpio_hold_en()` + `gpio_deep_sleep_hold_en()` cho 2 chân non-RTC `GPIO 16, 17`.
   * Khi bỏ 2 LED, phân biệt trạng thái trên **OLED SSD1306** kết hợp nhịp **Còi chip 5V** (1 bíp ngắn = đúng, 2 bíp ngắn = sai, bíp kéo dài = Lockout/Tamper).