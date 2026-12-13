# ĐẶC TẢ PHẦN CỨNG & SƠ ĐỒ CHÂN GPIO — THÀNH VIÊN 1

* **Dự án:** Offline Smart Lock for Short-Term Rentals (`Smart_lock`)
* **Phân hệ:** Thiết kế mạch điện tử & Ánh xạ chân ESP32-WROOM-32
* **Tham chiếu:** `SPEC.md` v1.0 (§7.2, §7.3)

---

## 1. Kiến trúc nguồn cách ly 2 nhánh

Để tránh sụt áp gây khởi động lại vi điều khiển (Brownout Reset) khi động cơ kéo chốt và đảm bảo dòng rò bằng `0 mA` khi khóa ở trạng thái nghỉ, mạch nguồn được chia thành 2 nhánh độc lập:

1. **Nhánh động lực (6V):**
   * Nguồn cấp từ bộ 4 pin đại 1.5V mắc nối tiếp, gắn tụ hóa lọc nguồn $\ge 1000\,\mu\text{F}$ (10V/16V) đặt sát chân nguồn động cơ để bù dòng đỉnh.
   * Sử dụng mạch đóng/cắt nguồn dương (High-side switch) gồm **Transistor NPN C1815** kích cực Gate của **MOSFET kênh P IRF9540N** (có trở kéo lên 10 kΩ lên 6V). Khi không điều khiển chốt, nguồn cấp cho cầu H được ngắt hoàn toàn.
   * Tích hợp cổng nguồn khẩn cấp **USB-C 5V** bên ngoài, cách ly qua **Diode Schottky 1N5819** để chống dòng sạc ngược vào pin.
2. **Nhánh điều khiển (3.3V):**
   * Sử dụng IC/module ổn áp tuyến tính **3.3V** (AMS1117-3.3 / HT7333) nuôi riêng **ESP32-WROOM-32**, màn hình **OLED SSD1306** và module thời gian thực **DS3231**.

---

## 2. Bảng ánh xạ chân GPIO trên ESP32-WROOM-32

Sơ đồ chân tuân thủ nghiêm ngặt quy tắc an toàn phần cứng của ESP32: tránh hoàn toàn chân Flash (`GPIO 6–11`), UART0 (`GPIO 1, 3`), chân Strapping (`GPIO 0, 2, 5, 12, 15`) và không dùng `ADC2` (do xung đột khi bật BLE).

| Khối chức năng | Linh kiện thực tế | Chân GPIO ESP32 | Yêu cầu đấu nối & Mạch phụ trợ |
| :--- | :--- | :--- | :--- |
| **Bus I2C dùng chung** | OLED SSD1306 & DS3231 RTC | `GPIO 21` (SDA)<br>`GPIO 22` (SCL) | Dùng chung 1 bus; gắn 2 điện trở kéo lên **4.7 kΩ** lên nguồn **3.3V**. |
| **Bàn phím cảm ứng** | Cảm biến chạm TTP229 (16 phím) | `GPIO 25` (SCL)<br>`GPIO 26` (SDO) | Hàn jumper `TP2` bật đủ 16 phím; `GPIO 26` là chân RTC GPIO hỗ trợ đánh thức Deep-sleep (`EXT0`/`EXT1`). |
| **Ngắt nguồn động cơ** | C1815 + IRF9540N | `GPIO 19` | Nối qua trở **1 kΩ** vào cực B của C1815; cực G của IRF9540N kéo lên **6V** bằng trở **10 kΩ** (`HIGH` = cấp nguồn, `LOW` = ngắt). |
| **Cầu H điều khiển chốt** | TB6612FNG + Động cơ GA12-N20 (6V) | `GPIO 13` (AIN1)<br>`GPIO 14` (AIN2)<br>`GPIO 18` (PWMA)<br>`GPIO 27` (STBY) | Kéo `STBY` (`GPIO 27`) xuống `LOW` khi chốt đứng yên để đưa TB6612FNG về chế độ ngủ. |
| **Âm báo trạng thái** | Còi chip 5V + C1815 | `GPIO 23` | Nối qua trở **1 kΩ** vào cực B của C1815 để đóng/cắt nguồn 5V cho còi chip. |
| **Đèn báo trạng thái** | LED Xanh & LED Đỏ | `GPIO 16` (Xanh)<br>`GPIO 17` (Đỏ) | Mắc nối tiếp điện trở hạn dòng **220 Ω – 330 Ω** xuống GND. |
| **Đo điện áp pin** | Cầu phân áp (`ADC1_CH6`) | `GPIO 34` *(Input-only)* | Cầu phân áp 2 điện trở **10 kΩ** + tụ gốm lọc nhiễu **100 nF** xuống GND. |
| **Cảm biến cửa** | Reed Switch MC-38 | `GPIO 35` *(Input-only)* | Chân không có kéo lên nội → bắt buộc gắn trở kéo lên ngoài **10 kΩ** lên **3.3V**. |
| **Nút nhấn cứng Setup** | Tactile Switch (mặt trong) | `GPIO 36 / VP` *(Input-only)* | Chân không có kéo lên nội → bắt buộc gắn trở kéo lên ngoài **10 kΩ** lên **3.3V**, nhấn kéo xuống GND (`Active LOW`). |

---

## 3. Ranh giới tin cậy phần cứng (Trust Boundary)

* Toàn bộ chân dữ liệu của **DS3231**, **TTP229**, **Reed Switch** và **nút Setup** được đi dây bên trong hộp khóa mặt sau cửa.
* Tuyệt đối không mở giao diện nhận lệnh mở khóa dạng văn bản thuần (plaintext) qua cổng UART/Serial (`CP2102`); mọi xác thực PIN, Nonce và HMAC đều thực thi khép kín bên trong ESP32.