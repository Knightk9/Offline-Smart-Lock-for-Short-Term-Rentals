# Danh sách Vấn đề Kỹ thuật Cần Chốt với Trưởng Lab (Trước khi Khóa `architecture.md` & `SPEC.md`)

- **Mục đích tài liệu:** Tổng hợp các điểm mâu thuẫn, thiếu hụt kỹ thuật giữa bộ tài liệu thiết kế hiện có và các câu hỏi về nền tảng triển khai để thống nhất với Trưởng lab trước khi chốt kiến trúc (`docs/architecture.md`) và đặc tả nguồn chân lý (`SPEC.md`).
- **Tài liệu đã đối chiếu:**
  1. `archinve/Bao_cao_Dinh_huong_Thiet_ke_va_Phan_cong_Du_an_Khoa_Thong_Minh_Offline.pdf`
  2. `Kiến trúc Bảo mật & Hệ thống BLE — Khóa Cửa Thông Minh Offline (Lock ESP32 & Mobile App).docx`
  3. `archinve/Báo cáo Kỹ thuật Chi tiết_ Thuật toán Sinh Mật khẩu Ngoại tuyến Tweak-StartHour (Feistel 29-bit) — Khóa Thông Minh ESP32.pdf`
  4. `archinve/Đặc tả Chi tiết GATT Profile, Gói tin Nhị phân & Giao thức Truyền tải Notify — Khóa Thông Minh BLE.pdf`
  5. `archinve/Đặc tả Kiến trúc & Giao diện Module (API Interface)_ BLE Security & Offline Time-PIN — Khóa Thông Minh ESP32 & Mobile App.pdf`
  6. 17 bài báo/luận văn tham khảo trong `archinve/` và `docs/architecture.md` hiện hành.

---

## Phần 1: 8 Điểm Mâu Thuẫn / Thiếu Hụt Kỹ Thuật & Phương Án Đề Xuất

Nếu không chốt 8 điểm dưới đây trong `SPEC.md`, code giữa các thành viên (đặc biệt giữa Firmware ESP32 và Mobile/Host App) sẽ **không khớp từng byte**.

### Vấn đề 1: Thứ tự Byte (Endianness) mâu thuẫn giữa 3 tài liệu
- **Hiện trạng:**
  - `Đặc tả GATT Profile` quy định **Little-Endian** cho gói tin BLE (ví dụ trong §5: `3854 mV = 0E 0F`).
  - `Báo cáo Feistel 29-bit` quy định **Big-Endian** cho dữ liệu đưa vào HMAC (`DeviceID`, `T`, `d`, `R`, `L`).
  - `Đặc tả API Interface (§4)` lại ghi **Big-Endian cho cả HMAC lẫn đóng gói nhị phân BLE**.
- **Phương án đề xuất:**
  - **Phương án A (Khuyến nghị):** Giữ **Little-Endian** cho toàn bộ Payload nhị phân BLE (để khớp ví dụ byte trong `GATT Profile §5` và tự nhiên trên ESP32/ARM), và dùng **Big-Endian** cho chuỗi đầu vào HMAC của thuật toán Feistel — ghi rõ từng trường trong `SPEC.md` và khóa bằng file Test Vector JSON.
  - **Phương án B:** Thống nhất **100% Big-Endian** (Network Byte Order) cho cả BLE Payload và HMAC (sửa lại ví dụ ở `GATT Profile §5`).
- **Quyết định Trưởng lab:** `[ ] Phương án A` / `[ ] Phương án B`

---

### Vấn đề 2: Bảng Opcode BLE chưa đồng nhất & thiếu lệnh `CMD_BLACKLIST_PIN`
- **Hiện trạng:**
  - `GATT Profile §3.1` dùng các Opcode: `0x01` (`CMD_PROVISION_INIT`), `0x02` (`CMD_PROVISION_CONFIRM`), `0x10` (`CMD_HELLO`), `0x20` (`CMD_UNLOCK`), `0x21` (`CMD_SYNC_TIME`), `0x22` (`CMD_GET_LOGS`), `0x23` (`CMD_CHANGE_MASTER_PIN`), `0x30` (`CMD_UNPAIR`) — nhưng **thiếu lệnh `CMD_BLACKLIST_PIN`** (bắt buộc cho `FR-08` thu hồi mã trước hạn).
  - `API Interface (sl_types.h)` lại đánh số `sl_cmd_id_t` từ `0x01..0x06` (lệch mã hex) và **thiếu `CMD_CHANGE_MASTER_PIN`**.
  - `GATT Profile` dùng tham số `(start_idx, max_count)` cho `CMD_GET_LOGS`, trong khi `sl_ble_proto.h` dùng `(page_idx)`.
- **Phương án đề xuất:**
  - Hợp nhất theo bảng `GATT Profile`: giữ bộ mã `0x01..0x30`, bổ sung **`0x24 = CMD_BLACKLIST_PIN`** với payload `pin_hash[8B] || expire_hour_utc[4B]` (hoặc `pin_digits[9B] || expire_hour_utc[4B]`), đồng bộ lại enum `sl_cmd_id_t` đúng mã hex, và thống nhất dùng `(start_idx, max_count)` trong `on_get_logs` để hỗ trợ tiếp tục khi đứt sóng (Resume).
- **Quyết định Trưởng lab:** `[ ] Đồng ý` / `[ ] Điều chỉnh: ...`

---

### Vấn đề 3: Khóa `K_TOTP (20B)` vs `K_PIN (32B)` & thiếu `DeviceID` khi Provisioning
- **Hiện trạng:**
  - File `.docx` (bản cũ) dùng `K_TOTP` kích thước 20 byte (`info = "PIN_TOTP_V1"`) cho TOTP RFC 6238.
  - Hai tài liệu mới (`Feistel` + `API Interface`) chuyển sang **`K_PIN` 32 byte** cho mạng Feistel và dùng `DeviceID (uint32)` làm đầu vào tách miền.
  - Tuy nhiên, gói `RESP_PROVISION_SEED` trong `GATT Profile` hiện chỉ trả `master_seed (32B) || confirm_nonce (16B)` — **chưa truyền `device_id`** từ Khóa lên App, và **chưa chốt chuỗi `salt` / `info` chính thức** của HKDF-SHA256 cho `K_PIN`.
- **Phương án đề xuất:**
  - Loại bỏ `K_TOTP` cũ, chốt thống nhất **`K_PIN` (32 byte)**.
  - Chuẩn hóa HKDF-SHA256: `salt = uint32_BE(device_id)`, `info` lần lượt là `"BLE_ENC_V1"` (16B), `"BLE_MAC_V1"` (32B), `"PIN_FEISTEL_V1"` (32B).
  - Bổ sung **`device_id (4B)`** (lấy từ 4 byte cuối địa chỉ MAC BLE của ESP32) vào `RESP_PROVISION_SEED`: `master_seed (32B) || confirm_nonce (16B) || device_id (4B) = 52B` (vẫn vừa gọn 1 gói Notify MTU 185B).
- **Quyết định Trưởng lab:** `[ ] Đồng ý` / `[ ] Điều chỉnh: ...`

---

### Vấn đề 4: Bên nào sinh `Master_Seed` khi Provisioning lần đầu?
- **Hiện trạng:**
  - File `.docx §3.3` và `GATT Profile`: **ESP32 sinh `Master_Seed`** bằng HW TRNG (`esp_fill_random`) → gửi lên App → App trả `CMD_PROVISION_CONFIRM` (Proof-of-Possession).
  - Ngược lại, comment trong `SmartLockBleClient.kt` (`API Interface`) lại ghi *App sinh `Master_Seed` mới rồi gửi xuống khóa*.
- **Phương án đề xuất:**
  - Chốt theo `.docx` + `GATT Profile`: **ESP32 sinh `Master_Seed`** bằng bộ sinh số ngẫu nhiên phần cứng (HW TRNG) để đảm bảo entropy chuẩn phần cứng và giữ nguyên luồng `CMD_PROVISION_INIT -> RESP_PROVISION_SEED -> CMD_PROVISION_CONFIRM`.
- **Quyết định Trưởng lab:** `[ ] ESP32 sinh (Khuyến nghị)` / `[ ] App sinh`

---

### Vấn đề 5: Thiếu tham số `IV` & `Nonce` trong chữ ký hàm API Interface
- **Hiện trạng:**
  - Trong `sl_crypto.h`, hàm `sl_crypto_etm_encrypt` và `sl_crypto_etm_decrypt` **thiếu tham số `iv[16]`** (trong khi gói tin `GATT Profile` bắt buộc mang `IV [16B]` đi kèm `Ciphertext`).
  - Trong `SmartLockCryptoEngine.kt`, hàm `encryptBleFrame` và `decryptBleFrame` **thiếu tham số `nonce: ByteArray` và `flags: Byte`**.
- **Phương án đề xuất:**
  - Bổ sung tường minh tham số `iv[16]` vào `sl_crypto_etm_encrypt/decrypt` (encrypt trả ra `out_iv[16]`, decrypt nhận `iv[16]`), và bổ sung `nonce: ByteArray` + `flags: Byte` vào `SmartLockCryptoEngine`.
- **Quyết định Trưởng lab:** `[ ] Đồng ý` / `[ ] Điều chỉnh: ...`

---

### Vấn đề 6: Audit Log thiếu Hash-Chain (`FR-13`), mã định danh khách (`FR-10`) & sự kiện RTC Tamper (`FR-14`)
- **Hiện trạng:**
  - Bản ghi Nhật ký trong `GATT Profile §3.2` hiện có **12 Bytes** (`log_id 2B`, `timestamp_utc 4B`, `event_type 1B`, `result_code 1B`, `meta 4B`).
  - Cấu trúc này **chưa có trường băm nối chuỗi (Hash-Chain)** nên chưa đáp ứng được `FR-13` và kịch bản tấn công #3 (*sửa thử dữ liệu trong bộ nhớ nhật ký*).
  - Chưa có mã `event_type` cho các sự kiện: `RTC_TAMPER`, `LOCKOUT_TRIGGERED`, `BLE_REPLAY_REJECTED`, `PIN_REVOKED`, `DOOR_FORCED_OPEN`.
- **Phương án đề xuất:**
  - Mở rộng bản ghi Audit Log lên **20 Bytes cố định**:
    - `log_id` (2B) + `timestamp_utc` (4B) + `event_type` (1B) + `result_code` (1B)
    - `pin_short_id` (4B): 4 byte đầu của `PinHash_8B` (hoặc `batt_mv` khi sự kiện là BLE) để Host App đối chiếu ra tên khách (`FR-10`).
    - `chain_hash` (8B): 8 byte đầu của `SHA-256(prev_chain_hash[8B] || record_bytes[0..11])` để App phát hiện ngay mọi sửa/xóa bản ghi (`FR-13`).
  - Với 20B/bản ghi: kéo **6 bản ghi/trang** = `120B + 6B metadata = 126B plaintext` → đệm `128B ciphertext` → tổng gói BLE `164B < 182B` (vẫn chạy 1 gói không phân mảnh ở MTU 185B; kéo 50 log mất ~9 trang < 2 giây, đạt `NFR-01`).
- **Quyết định Trưởng lab:** `[ ] Đồng ý bản ghi 20B Hash-Chained` / `[ ] Giữ 12B`

---

### Vấn đề 7: Các phần của Thành viên 1 & Thành viên 3 chưa được đặc tả trong 4 file mới
- **Hiện trạng:** 4 tài liệu mới tập trung sâu vào **Security + BLE + Offline PIN** (phần TV4 & TV2), nhưng `SPEC.md` toàn dự án cần thêm 2 phần còn thiếu từ `Bao_cao_...pdf`:
  1. **Phần Thành viên 1 (HAL & Phần cứng):** Chưa có API chuẩn cho `Keypad` (ma trận phím + ngắt đánh thức Deep-sleep), `OLED` (hiển thị 2–3 dòng + Passkey), `Buzzer/LED`, `Motor/Servo` (cơ cấu chốt + tránh sụt áp), `DS3231` (đọc Unix Timestamp + đọc cờ `OSF` báo mất nguồn dao động ở thanh ghi `0x0F`), `Door Sensor` (cảm biến từ chống đẩy chốt khi cửa mở), và `Battery ADC`.
  2. **Phần Thành viên 3 (Core FSM & Storage):** Chưa đặc tả chi tiết:
     - **Decoy PIN (`FR-12`):** Quy tắc tách tối đa 8 chữ số nhiễu ở đầu trước chuỗi PIN thật 9 số (hoặc Master PIN 6–8 số) — *lưu ý cần phân biệt rõ độ dài khi người dùng bấm phím `#` xác nhận*.
     - **Master PIN (`FR-13`):** Lưu dạng `PBKDF2-HMAC-SHA256` (hoặc `SHA-256 + Salt` 16B) trong NVS.
     - **RTC Tamper (`FR-14`):** Kiểm tra cờ `OSF` trên DS3231 + kiểm tra thời gian chạy lùi (`now_utc < last_valid_utc` lưu định kỳ trong NVS) → nếu phát hiện bất thường thì khóa toàn bộ mã PIN tạm thời và ghi log `RTC_TAMPER`.
     - **Bố cục NVS Flash & Auto-Relock (`FR-03`, `NFR-03`):** Vòng đệm 100–200 log, Whitelist ≤ 199, Blacklist ≥ 32, Used One-time Set.
- **Phương án đề xuất:** Bổ sung đầy đủ 2 chương **HAL Interface Contract (TV1)** và **Lock Master FSM + Security Controls (TV3)** vào `docs/architecture.md` và `SPEC.md`.
- **Quyết định Trưởng lab:** `[ ] Đồng ý` / `[ ] Bổ sung thêm: ...`

---

### Vấn đề 8: Chốt cấu hình Feistel & Thời gian Lockout (An toàn vs. Demo)
- **Hiện trạng:**
  - `Báo cáo Feistel` để mở 2 tùy chọn: `29-bit thuần` vs `Cycle-Walking 30-bit`, và `V=4 (15-bit AuthTag)` vs `V=1 (17-bit AuthTag)`.
  - Thời gian khóa bàn phím khi nhập sai 5 lần: `API Interface` ghi `300s (5 phút)`, trong khi `Bao_cao_...pdf (FR-12)` ghi `30–60 giây`.
- **Phương án đề xuất:**
  - **Feistel:** Chốt cứng compile-time **`use_cycle_walking = true`** (30-bit `15b+15b`, phủ đều 9 chữ số `000000000..999999999`) và **`enable_variance = false`** (`V=1`, tối đa hóa `AuthTag` lên **17-bit**, FAR ≈ `1 / 62.893`).
  - **Lockout:** Chốt cấu hình mặc định **`60 giây`** cho lần khóa đầu tiên sau 5 lần sai liên tiếp (hoặc lũy tiến `60s -> 300s` ở các đợt sai kế tiếp) để vừa đáp ứng `FR-12` vừa dễ trình diễn trực tiếp trước hội đồng trong thời gian có hạn.
- **Quyết định Trưởng lab:** `[ ] Đồng ý (Cycle-Walking 30-bit + V=1 + Lockout 60s)` / `[ ] Khác: ...`

---

## Phần 2: Câu Hỏi Chốt Nền Tảng Triển Khai & Tổ Chức Repo

1. **Firmware trên Khóa (TV1, TV3, TV4):**
   - Dùng **C thuần trên ESP-IDF (v5.x) + NimBLE + mbedTLS** đúng như 4 tài liệu đặc tả mới, hay dùng **Arduino Framework / PlatformIO**?
   - *Lưu ý:* ESP-IDF + NimBLE hỗ trợ sẵn LE Secure Connections, Passkey OLED, NVS Encryption, HW AES/SHA/TRNG và Deep-sleep nhanh (~1–1.5s); Arduino BLE (Bluedroid) tốn RAM hơn và khó tinh chỉnh ENC_MITM/Passkey.

2. **Ứng dụng phía Chủ nhà (TV2):**
   - Nhóm sẽ triển khai App Chủ nhà bằng nền tảng nào?
     - `[ ] Android Native (Kotlin)` (khớp trực tiếp các interface `.kt` trong `API Interface`)
     - `[ ] Flutter (Dart)` (dùng `flutter_blue_plus` + `pointycastle`)
     - `[ ] Python Desktop/Web` (dùng `bleak` + `cryptography` + FastAPI/Streamlit/Tkinter chạy trên Laptop để demo nhanh với ESP32)

3. **Vai trò của Python & `pytest` trong Repo này:**
   - Hiện tại `GEMINI.md` và `README.md` có cấu hình `ACTIVE_MODE: CV_ENGINEERING` (có vẻ là template cũ: yêu cầu tensor shape và output envelope kiểu CV) và lệnh test `pytest tests/ -v`, `black`, `flake8`.
   - Đề xuất:
     - Dùng **Python 3.11+ (`pytest`)** làm **Reference Crypto Engine** (HKDF, Feistel 30-bit, AES-128-CBC + HMAC-SHA256, Log Hash-Chain), tự động sinh **JSON Test Vectors** để đối chiếu 100% giữa C (`gcc` unit test) và App (`NFR-04`), đồng thời viết **4 kịch bản kiểm thử tấn công BLE/Crypto** (`NFR-06`).
     - Cập nhật lại `GEMINI.md` và `README.md` từ `CV_ENGINEERING` sang đúng ngữ cảnh **Embedded IoT & Security (ESP-IDF C + Python Reference/Test)**.
   - **Quyết định Trưởng lab:** `[ ] Đồng ý` / `[ ] Điều chỉnh: ...`

---

## Phần 3: Các Yêu Cầu Phần Cứng & Bảo Mật Tham Chiếu Từ 17 Bài Báo (Xác Nhận Đưa Vào `SPEC.md`)

Từ khảo sát 17 tài liệu trong `archinve/`, đề xuất chốt các ràng buộc phần cứng sau vào `SPEC.md` để tránh các lỗi phổ biến:
1. **Chống sụt áp/reset MCU khi kéo chốt:** Tách đường nguồn động cơ/servo khỏi nguồn 3.3V cấp cho ESP32 + DS3231; dùng tụ lọc dung lượng lớn + MOSFET/driver có diode dập xung (flyback); ưu tiên chốt Motor/Servo có dòng giữ bằng 0 khi đứng yên (không dùng solenoid giữ điện liên tục).
2. **Cảm biến cửa & tự động khóa lại (`FR-03`):** Dùng cảm biến từ (reed switch / Hall) có lọc nhiễu (debounce) để khóa chỉ đẩy chốt khi cửa đã khép kín.
3. **Nguồn dự phòng khẩn cấp & chốt cơ (`FR-02`):** Giữ cổng cấp nguồn khẩn cấp bên ngoài (USB-C / 5V) hoặc chìa cơ dự phòng khi pin yếu; ngăn pin đặt ở mặt trong cửa.
4. **Ranh giới tin cậy (Trust Boundary):** Mọi phép kiểm chứng PIN/Nonce/HMAC phải chạy hoàn toàn trong ESP32, không nhận lệnh mở khóa plaintext qua UART/serial trung gian.
