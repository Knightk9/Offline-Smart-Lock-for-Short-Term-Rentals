# THƯ VIỆN DRIVER ESP-IDF V5.X & GIAO DIỆN API HAL — THÀNH VIÊN 1

* **Dự án:** Offline Smart Lock for Short-Term Rentals (`Smart_lock`)
* **Phân hệ:** Firmware Lớp trừu tượng phần cứng (HAL)
* **Đối tượng nhận bàn giao:** Thành viên 3 (Core FSM & NVS), Thành viên 4 (Security & BLE)
* **Tham chiếu:** `SPEC.md` v1.0 (§7.1, §8)

---

## 1. Danh sách Driver & Thư viện ESP-IDF v5.x sử dụng

Toàn bộ driver được viết bằng **C thuần trên ESP-IDF v5.x**, thống nhất dùng **1 handle bus I2C mới (`driver/i2c_master.h`)** để tránh xung đột với driver I2C cũ và tiết kiệm RAM tối đa cho ngăn xếp `NimBLE`.

| Khối ngoại vi | Header / Component ESP-IDF v5.x | Chi tiết triển khai kỹ thuật |
| :--- | :--- | :--- |
| **OLED SSD1306 (128×64 I2C)** | `espressif/esp_lcd_ssd1306`<br>`driver/i2c_master.h` | Cài qua Component Manager (`idf.py add-dependency "espressif/esp_lcd_ssd1306"`). Dùng font bitmap 8×8 nội bộ, **không dùng LVGL**. |
| **DS3231 RTC (I2C)** | Driver C tự viết (~100 dòng)<br>`driver/i2c_master.h` | Dùng chung handle bus I2C với OLED; đọc/ghi thời gian BCD (UTC+0) và đọc/xóa bit 7 (`OSF`) tại thanh ghi `0x0F`. |
| **Bàn phím chạm TTP229** | `driver/gpio.h`<br>`esp_sleep.h` (`EXT0`/`EXT1`) | Giao tiếp nối tiếp 2 dây (`SCL`, `SDO`, ~60 dòng C): chân `SDO` đánh thức ESP32 từ Deep-sleep, phát 16 xung `SCL` để đọc phím và ánh xạ sang ký tự `'0'..'9'`, `'*'`, `'#'`. |
| **Chốt cửa (N20 + TB6612FNG)** | `driver/gpio.h`<br>`driver/ledc.h`<br>`esp_timer.h` | Mở MOSFET `IRF9540N` (`GPIO 19`), bật `STBY`, xuất chiều quay thuận/nghịch trên `AIN1/AIN2` + PWM `PWMA` trong khoảng thời gian hành trình chốt, sau đó ngắt nguồn về `0 mA`. |
| **Còi chip 5V & LED** | `driver/gpio.h` | Kích cực B transistor `C1815` (`GPIO 23`) cho còi 5V; điều khiển trực tiếp `GPIO 16` (Xanh) và `GPIO 17` (Đỏ). |
| **Cảm biến cửa (Reed Switch)** | `driver/gpio.h`<br>`esp_timer.h` | Đọc trạng thái mức logic trên `GPIO 35` kèm bộ lọc chống dội phần mềm (**debounce cố định 50 ms**). |
| **Nút nhấn Setup** | `driver/gpio.h` | Đọc trạng thái `GPIO 36` (`Active LOW`), hỗ trợ phát hiện nhấn giữ 3 giây khi vào Setup Mode. |
| **Đo điện áp pin** | `esp_adc/adc_oneshot.h`<br>`esp_adc/adc_cali.h` | Đọc kênh `ADC1_CH6` (`GPIO 34`), áp dụng đường cong hiệu chuẩn của ESP-IDF và nhân hệ số cầu phân áp 1/2 để trả về đơn vị `mV`. |

---

## 2. Giao diện lập trình bàn giao (`sl_hal.h`)

Thành viên 3 (FSM) và Thành viên 4 (BLE/Crypto) chỉ gọi các hàm chuẩn hóa dưới đây mà không cần quan tâm chi tiết điều khiển chân phần cứng bên dưới:

```c
#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Khởi tạo toàn bộ ngoại vi HAL (I2C bus chung, OLED, DS3231, TTP229,
 *        cầu H TB6612FNG + MOSFET, Buzzer/LED, Reed Switch, Setup Button, ADC1).
 */
esp_err_t sl_hal_init(void);

/* --- 1. Bàn phím chạm TTP229 & Quản lý ngủ sâu --- */
/**
 * @brief Đọc phím bấm từ TTP229 (non-blocking).
 * @return Ký tự ASCII ('0'..'9', '*', '#') hoặc '\0' nếu không có phím mới.
 */
char sl_hal_keypad_get_key(void);

/**
 * @brief Cấu hình chân SDO của TTP229 làm nguồn đánh thức và đưa ESP32 vào Deep-sleep.
 */
void sl_hal_enter_deep_sleep(void);

/* --- 2. Màn hình OLED SSD1306 --- */
void sl_hal_oled_clear(void);
void sl_hal_oled_print_line(uint8_t line, const char *text); // line: 0..2
void sl_hal_oled_show_passkey(uint32_t passkey_6d);
void sl_hal_oled_show_rtc_error(void); // Hiển thị "RTC ERR - SYNC BLE"

/* --- 3. Đồng hồ thời gian thực DS3231 --- */
/**
 * @brief Đọc thời gian Unix UTC+0 từ DS3231.
 * @return ESP_OK nếu hợp lệ; ESP_ERR_INVALID_STATE nếu OSF == 1; ESP_FAIL nếu lỗi I2C.
 */
esp_err_t sl_hal_rtc_get_utc(uint32_t *out_utc);

/**
 * @brief Ghi giờ UTC mới xuống DS3231 và xóa cờ OSF (bit 7 thanh ghi 0x0F).
 */
esp_err_t sl_hal_rtc_set_utc(uint32_t new_utc);

/**
 * @brief Kiểm tra nhanh trạng thái tin cậy phần cứng DS3231 (I2C ACK & OSF == 0).
 */
bool sl_hal_rtc_is_healthy(void);

/* --- 4. Cơ cấu chốt cửa (IRF9540N + TB6612FNG + Động cơ N20) --- */
esp_err_t sl_hal_lock_unlock(void);   // Mở chốt và ngắt nguồn động cơ
esp_err_t sl_hal_lock_lock(void);     // Khóa chốt và ngắt nguồn động cơ
bool      sl_hal_lock_is_unlocked(void);

/* --- 5. Cảm biến cửa, Pin, Nút Setup & Âm báo/LED --- */
bool     sl_hal_door_is_closed(void); // Đã lọc debounce 50 ms
bool     sl_hal_setup_btn_pressed(void);
uint16_t sl_hal_battery_read_mv(void); // Trả về điện áp pin thực tế (mV)

void sl_hal_buzzer_beep(uint16_t duration_ms, uint8_t repeat);
void sl_hal_led_set(bool green_on, bool red_on);

#ifdef __cplusplus
}
#endif
```

---

## 3. Lưu ý tích hợp cho Thành viên 3 & Thành viên 4

1. **Xử lý phím đánh thức đầu tiên:** Khi người dùng chạm bàn phím để đánh thức ESP32 từ `Deep-sleep`, hệ thống mất khoảng `250–400 ms` để khởi động lại ngăn xếp BLE và màn hình OLED. Thành viên 3 cần cấu hình trạng thái `INPUT` nhận phím chạm đầu tiên làm tín hiệu bật sáng màn hình (`Wake`), sau đó mới bắt đầu nhận chuỗi 6 hoặc 9 chữ số + `#`.
2. **Bảo vệ bus I2C đa tác vụ:** Vì cả task hiển thị OLED (FSM) và task đồng bộ giờ `CMD_SYNC_TIME` (BLE) đều truy cập chung `i2c_master_bus_handle_t`, lớp `sl_hal` đã bọc sẵn `SemaphoreHandle_t` (Mutex) bên trong các hàm `sl_hal_oled_*` và `sl_hal_rtc_*` để tránh xung đột giao tiếp.