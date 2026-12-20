# THIẾT KẾ SƠ ĐỒ KHỐI CHỨC NĂNG & KIẾN TRÚC HỆ THỐNG (`Smart_lock`)

* **Dự án:** Khóa Cửa Thông Minh Ngoại Tuyến cho Lưu Trú Ngắn Hạn (*Offline Smart Lock for Short-Term Rentals*)
* **Phân hệ:** Thiết kế Kiến trúc Chức năng & Tích hợp Hệ thống (Thành viên 3)
* **Mức độ bảo mật:** `RED`
* **Tài liệu tham chiếu:** `SPEC.md` v1.0, `quyet_dinh_chot_spec_v1.md` v1.0, `firmware/components/sl_sec/include/`, `firmware/components/sl_hal/include/`, `rule.md`

> **Cấu hình phần cứng hiện hành (đã tinh gọn):**
>
> * **Giữ lại:** `ESP32-WROOM-32` (cấp nguồn trực tiếp qua USB Type-C / 3.3V trên bo), **Bàn phím ma trận 4×4 V1 — Phím dán (`PVX83288`, 77×69 mm, cáp 88 mm, 8 chân, đấu nối dạng 3×4)**, **OLED SSD1306 (I2C)**, **DS3231 RTC (I2C)**, **Động cơ GA12-N20 + Cầu H TB6612FNG**, **Còi chip 5V + C1815**, **Nút Setup (`GPIO 36`)**, và bộ nhớ **NVS Flash nội bộ** trên ESP32.
> * **Đã lược bỏ:** Khối nguồn cách ly / mạch tiết kiệm năng lượng (pin 6V, diode, đo áp pin `ADC1` / `GPIO 34`, MOSFET `IRF9540N` cắt nguồn, cổng USB dự phòng), 2 đèn LED Xanh/Đỏ, chìa cơ, và cảm biến cửa **Reed Switch MC-38** (bỏ chức năng chống cậy cửa `DOOR_FORCED_OPEN`).

---

## 1. Sơ Đồ Khối Chức Năng Tổng Thể Hệ Thống

Hệ thống có **3 ngõ vào trực tiếp**:

1. **Bàn phím ma trận 3×4 (Chủ nhà / Khách):** nhập mã chủ 6 số hoặc mã ngoại tuyến 9 số.
2. **Flutter Owner App (BLE):** ghép đôi, mở khóa trực tiếp, đồng bộ giờ, thu hồi mã, tải nhật ký, hủy ghép đôi.
3. **Nút Setup mặt trong (`GPIO 36`):** nhấn giữ ≥ 3s để vào chế độ ghép đôi / đặt lại khóa.

### 1.1. Sơ đồ khối tổng quan (Mức 0)

![Sơ đồ khối chức năng tổng quan hệ thống Smart_Lock (Mức 0)](images/01_so_do_khoi_tong_quan.png)

### 1.2. Sơ đồ khối chi tiết (Mức 1 — Kèm GPIO & Ranh giới tin cậy)

![Sơ đồ khối chi tiết toàn hệ thống & ranh giới tin cậy (Mức 1)](images/02_so_do_khoi_chi_tiet.png)

---

## 2. Kiến Trúc Phần Mềm 4 Lớp Trong Firmware ESP32

Firmware trên ESP32-WROOM-32 (`ESP-IDF v5.x`) chia thành **4 lớp độc lập** theo chiều gọi từ trên xuống, cô lập dữ liệu mật mã (`Master_Seed`, `K_ENC`, `K_MAC`, `K_PIN`) và không dùng cấp phát động (MISRA-C).

![Kiến trúc phần mềm 4 lớp trong firmware ESP32-WROOM-32](images/03_kien_truc_firmware_4_lop.png)

---

## 3. Đặc Tả Các Khối Chức Năng Chính

### 3.1 Nhóm Phần Cứng & HAL (Lớp 1 — `sl_hal.h`)

|     Mã     | Khối chức năng                   | Phần cứng & Chân GPIO                                                                                                  | Chức năng & Ghi chú kỹ thuật                                                                                      |
| :----------: | :---------------------------------- | :------------------------------------------------------------------------------------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------- |
| **H1** | **Bàn phím & Đánh thức** | Bàn phím ma trận 4×4 V1 phím dán (`PVX83288`, đấu 3×4): Hàng `GPIO 4, 16, 17, 25`; Cột `GPIO 26, 32, 33` | Nhận phím `0–9`, `*`, `#` (bỏ cột A–D). 3 cột thuộc miền RTC để đánh thức `EXT1` từ Deep-sleep. |
| **H2** | **Đồng hồ RTC**            | DS3231 (pin CR2032); Bus I2C chung `GPIO 21` (SDA), `GPIO 22` (SCL)                                                   | Cung cấp `unix_utc` và cờ `OSF` (thanh ghi `0x0F`) cho xác minh mã theo giờ.                               |
| **H3** | **Hiển thị OLED**           | SSD1306 128×64; Bus I2C chung `GPIO 21/22`                                                                             | Hiển thị trạng thái nhập mã, Passkey 6 số khi ghép đôi, cảnh báo lỗi đồng hồ (`RTC ERR - SYNC BLE`). |
| **H4** | **Cơ cấu chốt cửa**       | TB6612FNG (`GPIO 13, 14, 18, 27`) + Động cơ GA12-N20                                                                 | Đóng/mở chốt 2 chiều theo thời gian hành trình cố định; đưa `STBY` về `LOW` khi chốt đứng yên.   |
| **H5** | **Nút Setup mặt trong**     | Nút nhấn (`GPIO 36/VP`, kéo lên ngoài 10 kΩ, Active LOW)                                                          | Nhấn giữ ≥ 3s để xóa liên kết cũ và vào chế độ khởi tạo ghép đôi (`SETUP_PROVISION`).             |
| **H6** | **Còi báo hiệu**           | Còi chip 5V + transistor C1815 (`GPIO 23`)                                                                             | Phát nhịp âm phân biệt hợp lệ, sai mã và cảnh báo khóa tạm thời (thay cho 2 đèn LED đã bỏ).         |

### 3.2 Nhóm Bảo Mật, Lưu Trữ & Giao Thức (Lớp 2 & 3 — `sl_sec`)

|     Mã     | Khối chức năng                        | Module Firmware                        | Chức năng cốt lõi                                                                                                                                                                                                                |
| :----------: | :--------------------------------------- | :------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **S1** | **Động cơ Mật mã**            | `sl_crypto.c/.h`                     | Dẫn xuất `K_ENC`, `K_MAC`, `K_PIN` bằng HKDF-SHA256 từ `Master_Seed`; TRNG; Encrypt-then-MAC (`AES-128-CBC + HMAC-SHA256`); PBKDF2-HMAC-SHA256 cho mã chủ; so sánh hằng thời gian & xóa RAM nhạy cảm.          |
| **S2** | **Xác minh PIN & Chống dò mã** | `sl_offline_pin.c/.h`                | Phân luồng mã chủ 6 số (PBKDF2) và mã ngoại tuyến 9 số (Pha 1 tra `B → U → W` trên NVS; Pha 2 giải mã Feistel 30-bit 6 vòng + Cycle-Walking cửa sổ 24h). Khóa lũy tiến `60s → 300s` sau mỗi 5 lần sai.   |
| **S3** | **Giao thức BLE & Audit Log**     | `sl_ble_proto.c/.h`                  | Đóng/mở khung BLE v1.0, chống phát lại bằng `Nonce 16B` dùng 1 lần (`< 10s`), hỗ trợ phân mảnh khi `MTU < 185B`, ngắt sau 3 lần sai xác thực, ghi nhật ký chuỗi băm SHA-256 (20B/bản ghi).               |
| **S4** | **GATT Server & Bonding**          | `sl_ble_gatt.c/.h`                   | Ngăn xếp NimBLE (`LE SC` + Passkey 6 số + `ENC_MITM`, `Max Bonds = 1`), dịch vụ Tunnel GATT (`RX_CMD` / `TX_RESP`), xóa bond khi `CMD_UNPAIR`.                                                                     |
| **S5** | **Lưu trữ NVS Flash**            | `sl_storage_nvs.c`, `sl_storage.h` | Nằm trong Flash nội bộ ESP32: lưu `Master_Seed`, `device_id`, hash mã chủ, `last_valid_utc`, `rtc_trusted`, `anchor_chain_hash[8B]`, vòng đệm Log (`200×20B`), danh sách `W` (199), `U` (32), `B` (32). |

### 3.3 Khối Điều Phối Trung Tâm — Core FSM (Lớp 4 — `firmware/main/`)

* **`lock_fsm.c/.h`:** Quản lý 7 trạng thái (`SLEEP`, `INPUT`, `VERIFY`, `UNLOCK`, `LOCKOUT`, `SETUP_PROVISION`, `BLE_SYNC`), fail-safe ở nhánh `default:`.
* **Bộ đệm & Phân luồng PIN:** Nhận tối đa 9 số (`*` xóa, `#` xác nhận); tách `6 số` (Master) và `9 số` (Offline); xóa trắng buffer sau `VERIFY`.
* **Kiểm tra đồng hồ DS3231 (`RTC_TAMPER`):** Kiểm tra lỗi I2C, cờ `OSF` và tính đơn điệu so với `last_valid_utc` trên NVS khi khởi động và trước khi xác minh mã.
* **Điều khiển chốt & Cầu nối BLE (`app_ble_bridge.c/.h`):** Kích hoạt đóng/mở chốt theo thời gian hành trình và nối các callback lệnh BLE (`unlock`, `sync_time`, `get_logs`, `change_master_pin`, `blacklist_pin`, `unpair`) với FSM/HAL.

---

## 4. Luồng Dữ Liệu Chính (Data Flow)

### 4.1 Luồng Mở Khóa Ngoại Tuyến Bằng Bàn Phím (Offline PIN Flow)

![Luồng mở khóa ngoại tuyến bằng bàn phím (Offline PIN Flow)](images/04_luong_mo_khoa_offline_pin.png)

### 4.2 Luồng Quản Trị & Đồng Bộ Chủ Nhà Qua BLE (Owner BLE Flow)

![Luồng quản trị và đồng bộ chủ nhà qua BLE 2 lớp (Owner BLE Flow)](images/05_luong_quan_tri_ble.png)

---

## 5. Ranh Giới Tin Cậy & Ràng Buộc An Toàn

1. **Ranh giới tin cậy:** Mọi phép toán mật mã, xác minh PIN, kiểm tra `Nonce`/`HMAC` và quyết định mở chốt thực thi **100% nội bộ bên trong ESP32**; UART chỉ dùng để nạp/gỡ lỗi.
2. **Bảo vệ dữ liệu nhạy cảm:** Không lưu bản rõ PIN trên NVS; xóa trắng buffer PIN, `Master_Seed` và khóa phiên `K_T` bằng `mbedtls_platform_zeroize()` ngay khi thoát `VERIFY` / `SETUP_PROVISION`.
3. **Bộ nhớ tất định (MISRA-C):** Toàn bộ biến trạng thái và bảng `W`/`U`/`B`/Log cấp phát tĩnh, không dùng `malloc()`/`free()` hay đệ quy.
