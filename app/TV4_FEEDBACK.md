# Phản hồi & Duyệt Chốt Đặc tả BLE — TV4 (`sl_sec`) gửi TV2 (`tv2-flutter-app`)

- **Ngày phản hồi:** `2026-12-17`
- **Tài liệu đối chiếu:** `app/HANDOFF.md`, `SPEC.md` §3.3, `firmware/components/sl_sec/src/sl_ble_proto.c`, `tests/vectors/crypto_vectors_v1.json`
- **Nguyên tắc chốt:** Giữ nguyên **100% Firmware (`sl_sec`) & bộ JSON Test Vectors** làm nguồn chân lý duy nhất (*Single Source of Truth*); cập nhật `SPEC.md` theo Firmware.

---

## 1. Duyệt 3 điểm lệch `SPEC.md` TV2 đã nêu + Bổ sung điểm thứ 4

| # | Lệnh / Phản hồi | Bản `SPEC.md` cũ | **Bản CHỐT (theo Firmware & Test Vector)** | Hành động phía App (TV2) |
| :- | :--- | :--- | :--- | :--- |
| 1 | `RESP_LOGS (0xA2)` | `total_logs[2B] \|\| returned_count[1B] \|\| oldest_log_id[2B] \|\| reserved[1B]` | `total_logs[2B, u16LE] \|\| start_idx[2B, u16LE] \|\| count[1B] \|\| reserved[1B] \|\| records[count*20B]` (`HAS_MORE = 0x04` ở trường `Flags` của Header) | **Giữ nguyên** code App hiện tại (đã khớp `vector_05`). |
| 2 | `RESP_ERR (0xFF)` | `err_code[1B]` | `ref_opcode[1B] \|\| err_code[1B]` (2 byte, Mode A, `Flags = 0x02`) | **Giữ nguyên** code App hiện tại (`BleRespErr`). |
| 3 | `CMD_SYNC_TIME (0x21)` | `unix_utc[4B]` | `unix_utc[4B, u32LE] \|\| tz_offset_min[2B, i16LE]` (6 byte; UTC `>= 1767225600`, offset `-720..+840`) | **Giữ nguyên** code App hiện tại (đã khớp `vector_03`). |
| 4 | **`CMD_CHANGE_MASTER_PIN (0x23)`** *(lưu ý mới)* | `new_pin_ascii[6B]` (6 byte) | **`pin_len (0x06, 1B) \|\| new_pin_ascii[6B]`** (**7 byte**, ký tự `'0'..'9'`, khớp firmware & `vector_04`) | **Bám đúng 7 byte theo firmware & `vector_04`** khi cài đặt để không bị `ERR_INVALID_FRAME`. |

### Xác nhận 2 lệnh còn lại đã khớp 100% giữa `SPEC.md` và Firmware
- **`CMD_UNLOCK (0x20)` (4 byte, Mode B):** `action (0x01, 1B) || reserved[3B]` (`0x01 0x00 0x00 0x00`, `vector_02`).
- **`CMD_BLACKLIST_PIN (0x24)` (12 byte, Mode B):** `pin_hash[8B] || expire_hour_utc[4B, uint32_LE]` (`vector_04`), với `pin_hash = SHA-256(K_PIN || uint32_BE(C))[0..7]`.

---

## 2. Lưu ý tích hợp khi viết Transport BLE thật (`flutter_blue_plus`)

Thiết kế tách lớp `LockTransport` chỉ chuyển khung byte thô của TV2 rất tốt. Khi viết lớp BLE thật để ghép với ESP32, lưu ý 4 điểm thực tế từ firmware (`sl_ble_gatt.c` & `lock_fsm.c`):

1. **Vòng đời kết nối BLE (chủ động ngắt khi xong):**
   - Giữ chung 1 kết nối BLE xuyên suốt cặp `CMD_HELLO -> lệnh Mode B` (hoặc xuyên suốt các trang kéo `CMD_GET_LOGS`), sau đó **chủ động ngắt kết nối ngay khi hoàn tất**.
   - Lý do: ESP32 có timeout tự ngắt sau **15 giây rảnh**, và trong lúc BLE đang kết nối (`BLE_SYNC`), bàn phím cửa tạm khóa nhập PIN.
2. **Thứ tự xử lý `CMD_UNPAIR (0x30)`:**
   - Firmware gửi xong `RESP_OK` (Mode B), chờ `~200 ms` cho gói Notify truyền xong rồi mới chủ động ngắt kết nối và xóa Bond phía ESP32.
   - Phía App: đợi nhận & xác thực `RESP_OK` xong mới xóa `Master_Seed` và gọi xóa Bond OS; đồng thời bổ sung thông báo nhắc người dùng vào *Cài đặt Bluetooth → Quên thiết bị* nếu Android/iOS không xóa Bond tự động được bằng code (tránh lỗi `GATT 133` khi ghép lại).
3. **Thương lượng MTU & Fallback Chunking 2 byte:**
   - Gọi `requestMtu(247)` ngay sau khi Bond & Discover Services.
   - Nếu `negotiated_mtu >= 185`: gửi/nhận nguyên khung không phân mảnh.
   - Nếu `negotiated_mtu < 185`: bật phân mảnh 2 byte đầu (`chunk_idx || total_chunks`), firmware tự chèn độ trễ 20 ms giữa các mảnh Notify.
4. **Hàng đợi kiểm tra trên ESP32 thật:**
   - Xong 3 lệnh quản trị (`BLACKLIST_PIN`, `UNLOCK`, `CHANGE_MASTER_PIN`) và lớp `flutter_blue_plus`, TV2 + TV4 sẽ chạy kiểm chứng thực tế trên Android + ESP32 theo chuỗi: `Setup Mode (Passkey OLED) -> Provision -> Sync Time -> Unlock -> Get Logs -> Blacklist PIN -> Unpair -> Re-Provision`.
