# Bàn giao TV2 — Flutter Owner App (`tv2-flutter-app`)

## Đã xong
- Khung Flutter Android trong `app/`, giao diện `LockTransport` và khóa giả `MockLockTransport`.
- Đồng bộ nhật ký theo trang (tối đa 6 bản ghi × 20 byte), kiểm tra hash chain từ `anchor_chain_hash` kể cả khi bộ đệm quay vòng. Nhật ký hiện bản ghi mới nhất lên đầu.
- Time-PIN Feistel 30 bit, `PinHash_8B`, hash chain và **khung Mode B Encrypt-then-MAC** (`app/lib/crypto/ble_frame.dart`) **khớp từng byte với `tests/vectors/crypto_vectors_v1.json` của TV4**: vector 01–05, 07–10, 12, gồm CONFIRM, RESP_OK, UNPAIR, sửa 1 bit và phát lại (`app/test/crypto_vectors_test.dart`).
- Gán khách: tạo PIN phải nhập tên khách; nhật ký tra `pin_short_id` ra tên, không khớp thì hiện "Không rõ". Sổ PIN (`issued_pins.json`) được mã hoá AES-256-GCM bằng khoá cất trong secure storage.
- `master_seed` và `device_id` lưu trong `flutter_secure_storage`, không bao giờ in ra log hay UI. Chưa ghép đôi thì dùng seed demo (chế độ Mô phỏng).
- **Ghép đôi theo SPEC §3** (Agy làm luồng, TV2 sửa theo review):
  1. `bond(lockId)`: passkey 6 số do **hệ điều hành** hỏi (LE SC + `ENC_MITM`); app không có ô passkey. Khóa giả mô phỏng bằng hộp thoại "hệ thống (giả lập)".
  2. `CMD_PROVISION_INIT` payload rỗng → `RESP_PROVISION_SEED` 52 byte.
  3. Lưu seed vào secure storage → gửi `CMD_PROVISION_CONFIRM` (Mode B, `0x4F4B3031` dưới `confirm_nonce`) → chỉ báo thành công khi `RESP_OK` hợp lệ (ack `0x02`). Lỗi hoặc trả lời sai MAC thì xoá seed vừa lưu.
  4. App chỉ đổi sang khóa mới sau khi sổ khách tải xong (tránh mất PIN vừa tạo).
- **Huỷ ghép đôi** (tab Ghép đôi, có xác nhận): khóa thật được gửi `CMD_HELLO` rồi `CMD_UNPAIR` ("UNPR", Mode B dưới nonce đó). Ghép với khóa giả thì chỉ reset khóa giả. Luôn xoá seed, device_id và cờ khóa giả rồi về Mô phỏng ngay, không cần mở lại app. Nếu không báo được cho khóa thật, app hiện cảnh báo reset khóa bằng tay.
- Ghép với khóa giả lưu cờ `lock.source.v1 = mock`. Mở lại app thì khôi phục lên khóa giả, không rơi vào transport BLE chưa có.

## Còn dở
- **Mâu thuẫn metadata `RESP_LOGS`:** app đang theo firmware và vector_05 (`total_logs u16 | start_idx u16 | count u8 | reserved u8`). SPEC §3.3 vẫn ghi `returned_count | oldest_log_id`. Bản parser theo SPEC cũ ở `app/backup/` (không commit). Chờ nhóm chốt.
- **BLE thật chưa có** (`BleUnavailableTransport` báo lỗi mọi lệnh). Cần: quét, `createBond()` / bond iOS, ghi/nhận khung qua `RX_CMD`/`TX_RESP`, MTU 247, xoá bond OS khi huỷ ghép đôi, `CMD_BLACKLIST_PIN`.
- Nhật ký với khóa thật cần `CMD_GET_LOGS` Mode B. Khóa giả hiện trả payload đã giải mã.

## Quyết định và lý do
- Tách transport để demo và kiểm thử không cần ESP32. Seed và device ID của khóa giả chỉ dùng cho demo (trùng vector_01).
- Transport chỉ chuyển khung thô cho CONFIRM/UNPAIR. Mã hoá và kiểm tra MAC nằm ở `PairingService`, nên khi có BLE thật chỉ cần thay transport.
- Cờ khóa giả nằm trong secure storage cùng seed, nên một lần ghép demo không bị coi là khóa thật sau khi mở lại app.
- Huỷ ghép đôi giữ khoá sổ khách, để danh sách khách (đã mã hoá) còn sau khi ghép lại.
- Dùng PointyCastle cho SHA-256, HMAC, HKDF, AES-GCM (sổ khách) và AES-128-CBC (khung BLE).

## Bước tiếp theo
1. Chốt bố cục metadata `RESP_LOGS` với TV4 và sửa SPEC hoặc app cho khớp.
2. Viết transport BLE thật (`flutter_blue_plus`) theo giao diện `LockTransport` hiện có. Dùng lại `BleFrameCodec` cho mọi lệnh Mode B.
3. Cùng TV4 thử ghép đôi, huỷ ghép đôi và ghép lại trên Android với ESP32 thật, rồi mới thử thu hồi PIN qua BLE. Luôn chạy `flutter analyze` và `flutter test` trong `app/`.
