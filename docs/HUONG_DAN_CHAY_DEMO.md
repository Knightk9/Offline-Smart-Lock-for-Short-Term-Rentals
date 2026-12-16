# Hướng Dẫn Nạp & Chạy Demo Smart Lock (`Sodocha.md`)

Tài liệu chạy nhanh firmware demo trên **ESP32-WROOM-32** theo đúng sơ đồ chân trong [Sodocha.md](../Sodocha.md).

---

## 1. Kiểm tra nhanh chân đấu nối (`Sodocha.md`)

| Khối | Chân GPIO ESP32 | Ghi chú kiểm tra nhanh |
| :--- | :--- | :--- |
| **I2C chung (OLED `0x3C` + DS3231 `0x68`)** | `GPIO 21` (SDA), `GPIO 22` (SCL) | Có trở kéo lên `4.7 kΩ` lên `3.3V` |
| **Bàn phím cảm ứng TTP229 (16 phím)** | `GPIO 25` (SCL), `GPIO 26` (SDO) | Hàn jumper `TP2` (16 phím); jumper `TP1` mặc định Active-Low |
| **MOSFET cắt nguồn motor (C1815 → IRF9540N)** | `GPIO 19` | `HIGH` = cấp 6V cho TB6612, `LOW` = ngắt hoàn toàn |
| **Cầu H TB6612FNG + Động cơ N20** | `13` (AIN1), `14` (AIN2), `18` (PWMA), `27` (STBY) | `VM` lấy sau IRF9540N, `VCC` lấy `3.3V` |
| **Còi 5V (C1815) & LED Xanh / Đỏ** | `23` (Còi), `16` (Xanh), `17` (Đỏ) | LED mắc trở `220–330 Ω` xuống GND |
| **Đo áp pin (`ADC1_CH6`)** | `GPIO 34` | Cầu phân áp `10 kΩ / 10 kΩ` + tụ `100 nF` |
| **Jumper test cửa / Reed Switch** | `GPIO 35` | Trở kéo lên ngoài `10 kΩ` lên `3.3V`; **nối GND = cửa đóng** |
| **Nút nhấn Setup mặt trong** | `GPIO 36 (VP)` | Trở kéo lên ngoài `10 kΩ` lên `3.3V`; **nhấn kéo GND** |

---

## 2. Giai đoạn 1 — Kiểm tra từng ngoại vi (`SL_SELFTEST_MODE`)

Mở terminal đã nạp môi trường ESP-IDF (`source ~/esp/esp-idf/export.sh` hoặc đường dẫn cài đặt trên máy bạn):

```bash
cd /home/haianh/Desktop/HTN/Smart_Lock/firmware
idf.py set-target esp32
idf.py menuconfig
```

Vào mục **SmartLock Demo & Hardware Configuration**:
1. Bật **`[*] Enable Stage 1 Hardware Selftest Mode`** (`SL_SELFTEST_MODE`).
2. Lưu (`S`) và thoát (`Q`), sau đó build + nạp + xem log:

```bash
idf.py build flash monitor
```

**Kiểm tra đạt:**
- OLED hiện `SELFTEST MODE`, trạng thái `RTC`, điện áp `BAT:...mV`.
- LED Đỏ → LED Xanh sáng lần lượt, còi kêu 2 tiếng, motor quay mở rồi đóng lại 1 lần.
- Chạm từng ô trên bàn phím TTP229: log UART in `Key pressed: '...'` và OLED hiển thị ký tự; chạm `#` để đảo chiều đóng/mở chốt.
- *Lưu ý:* Nếu motor quay ngược chiều đóng/mở, vào `menuconfig` bật `SL_MOTOR_INVERT_DIR`. Nếu bàn phím TTP229 in sai số theo bố cục 4×4, bật `SL_TTP229_4X4_PHONE_MAP`.

---

## 3. Giai đoạn 2 — Chạy Demo Offline (Bàn phím → Mở khóa)

1. Vào lại `idf.py menuconfig` → **tắt `[ ] Enable Stage 1 Hardware Selftest Mode`**, giữ nguyên **`[*] Enable Demo Auto-Provision & RTC Fallback`** (`SL_DEMO_MODE = y`) và **`[ ] Enable ESP32 Hardware Deep-Sleep on Idle`** (`SL_ENABLE_DEEP_SLEEP = n`).
2. Build & nạp lại:
   ```bash
   idf.py build flash monitor
   ```
3. **Thử Master PIN mặc định:** bấm **`123456#`** → LED Xanh sáng, còi bíp dài, motor mở chốt.
4. **Thử Auto-Relock 5 giây:**
   - Rút jumper `GPIO 35` (cửa mở) → OLED hiện `DOOR OPEN`, chốt giữ mở.
   - Cắm lại jumper `GPIO 35` xuống GND (cửa đóng) → đếm ngược `RELOCK IN 5s` → motor tự khóa chốt.
5. **Thử Offline Time-PIN 9 chữ số (Duration / One-time / Permanent):**
   Trên PC chạy script sinh mã (dùng đúng seed & `device_id = 0xA1B2C3D4` của chế độ DEMO):
   ```bash
   cd /home/haianh/Desktop/HTN/Smart_Lock
   python3 tools/demo/gen_pin.py
   ```
   *(Nếu đồng hồ DS3231 trên board lệch giờ so với PC, lấy giá trị `UTC=...` in trên log UART của ESP32 rồi truyền `--utc <giá_trị>` vào `gen_pin.py`.)*
   - Nhập 9 số + `#` của mã **Duration** → mở được nhiều lần.
   - Nhập 9 số + `#` của mã **One-time** → mở được 1 lần; nhập lại lần 2 báo `OTP USED`.
6. **Thử chống Brute-Force (Lockout):** nhập sai 5 lần liên tiếp (ví dụ `000000#` × 5) → còi cảnh báo + khóa bàn phím `60s` (`LOCKED OUT!`).

---

## 4. Giai đoạn 3 — Thử nghiệm BLE & Ghép nối thật

Khi muốn kiểm tra ghép nối BLE thật (`SETUP_PROVISION`):
1. Nhấn giữ nút Setup (`GPIO 36`) **3 giây** (hoặc giữ khi bấm nút Reset EN). Khóa xóa credential cũ, chuyển sang `SETUP MODE` và quảng bá tên `SLOCK-XXXX`.
2. Trên PC (đã cài `bleak`), chạy kịch bản HIL tự động:
   ```bash
   python3 tools/hil_test/test_ble_hil.py --device SLOCK-C3D4 --provision
   ```
   OLED sẽ hiển thị `PASSKEY: XXXXXX` 6 số để nhập khi hệ điều hành hỏi ghép nối BLE.
