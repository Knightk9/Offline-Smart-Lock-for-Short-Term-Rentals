# Bàn giao TV2 — Flutter Owner App (`tv2-flutter-app`)

## Đã xong
- Khung Flutter Android trong `app/`, giao diện `LockTransport` và khóa giả `MockLockTransport`.
- Đồng bộ nhật ký theo trang (tối đa 6 bản ghi × 20 byte), kiểm tra hash chain từ `anchor_chain_hash` kể cả khi bộ đệm quay vòng.
- Time-PIN Feistel 30 bit, 6 vòng, cycle-walking, đủ 9 chữ số cho mã có thời hạn, một lần và vĩnh viễn.
- UI **Tạo PIN** cho chọn loại và giờ bắt đầu. **Nhật ký** hiển thị kết quả xác minh, cho mô phỏng sửa dữ liệu và khôi phục.

## Còn dở
- Tính `PinHash_8B`, gán khách qua `pin_short_id` và thu hồi PIN bằng `CMD_BLACKLIST_PIN`.
- Kết nối BLE thật, bonding và provisioning trên Android.
- Đối chiếu Feistel với `tests/vectors/crypto_vectors_v1.json` của TV4 khi có.

## Quyết định và lý do
- Tách transport để demo và kiểm thử không cần ESP32. Seed và device ID của khóa giả chỉ dùng cho demo.
- Dùng giá trị tham chiếu Python trong `app/test/offline_pin_test.dart` vì JSON hiện có dùng TOTP. Chưa xác nhận khớp với TV4.

## Bước tiếp theo
1. Triển khai `PinHash_8B` theo SPEC §2.3, dùng 4 byte đầu làm `pin_short_id` và kiểm thử hiển thị tên khách trên log giả.
2. Khi TV4 cung cấp JSON, so từng byte của `K_PIN`, PIN và `PinHash_8B`. Chạy `flutter analyze` và `flutter test` trong `app/`.
3. Cùng TV4 thử ghép đôi, thiết lập, hủy ghép đôi và thiết lập lại trên Android trước khi thử thu hồi PIN qua BLE.
