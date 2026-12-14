# Bàn giao TV2 — Flutter Owner App (`tv2-flutter-app`)

## Đã xong
- Khung Flutter Android trong `app/`, giao diện `LockTransport` và khóa giả `MockLockTransport`.
- Đồng bộ nhật ký theo trang (tối đa 6 bản ghi × 20 byte), kiểm tra hash chain từ `anchor_chain_hash` kể cả khi bộ đệm quay vòng.
- Time-PIN Feistel 30 bit, 6 vòng, cycle-walking, đủ 9 chữ số cho mã có thời hạn, một lần và vĩnh viễn.
- `PinHash_8B` (`pinHash8` trong `app/lib/crypto/offline_pin.dart`).
- **Time-PIN, `PinHash_8B` và hash chain đã khớp từng byte với `tests/vectors/crypto_vectors_v1.json` của TV4** (`app/test/crypto_vectors_test.dart` đọc trực tiếp file, báo lỗi nếu thiếu).
- UI **Tạo PIN** cho chọn loại, giờ bắt đầu và thời lượng. **Nhật ký** hiển thị kết quả xác minh, cho mô phỏng sửa dữ liệu và khôi phục.

## Còn dở
- **Mâu thuẫn metadata `RESP_LOGS`:** SPEC §3.3 ghi `total_logs || returned_count || oldest_log_id || reserved`, vector_05 của TV4 dùng `total_logs || start_idx || count || reserved`. App theo SPEC; test chưa kiểm tra metadata vector_05.
- Gán khách: dùng `pin_short_id` (4 byte đầu `PinHash_8B`) để hiện tên khách trên nhật ký.
- BLE thật: bonding, provisioning, gửi lệnh trên Android, gồm thu hồi PIN bằng `CMD_BLACKLIST_PIN`.

## Quyết định và lý do
- Tách transport để demo và kiểm thử không cần ESP32. Seed và device ID của khóa giả chỉ dùng cho demo (trùng vector_01).
- Đã merge `origin/main` vào nhánh này trên máy để có file vector thật; chưa push.
- Dùng PointyCastle cho SHA-256, HMAC và HKDF (gom trong `app/lib/crypto/primitives.dart`); sẽ dùng tiếp cho AES-128-CBC khi làm BLE.

## Bước tiếp theo
1. Chốt bố cục metadata `RESP_LOGS` với TV4 và sửa SPEC hoặc app cho khớp, rồi thêm kiểm tra metadata vector_05.
2. Gán khách qua `pin_short_id` và kiểm thử hiển thị tên khách trên log giả.
3. Cùng TV4 thử ghép đôi, thiết lập, hủy ghép đôi và thiết lập lại trên Android trước khi thử thu hồi PIN qua BLE. Chạy `flutter analyze` và `flutter test` trong `app/`.
