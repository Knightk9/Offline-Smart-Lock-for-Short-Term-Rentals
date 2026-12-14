# Member 2 — Flutter Owner App trong 4 giờ

Mục tiêu demo offline bằng dữ liệu giả trong `app/`. Bỏ BLE thật, bonding và provisioning. [SPEC.md](SPEC.md) đang ở trạng thái `DRAFT`. Theo README, chỉ bắt đầu sửa mã nguồn khi SPEC được duyệt (`APPROVED`).

## Lịch triển khai

1. **00:00–00:30 · Khung Flutter và transport** (§3). Tạo `app/`, định nghĩa `LockTransport` với `hello()` và `getLogs(startIdx, maxCount)`. Dùng `MockLockTransport` trong bộ nhớ để mô phỏng `RESP_NONCE` có `anchor_chain_hash` và `RESP_LOGS` có metadata 6 byte, tối đa 6 bản ghi/trang. Đọc số nguyên trong payload theo little-endian.
2. **00:30–01:50 · Time-PIN** (§2, §8). Viết `generateOfflinePin` bằng Dart và PointyCastle. Dẫn xuất `K_PIN` bằng HKDF-SHA256 với `device_id` big-endian. Dùng giờ UTC, AuthTag 17 bit, Feistel 30 bit (15 + 15, 6 vòng) và cycle-walking. Kiểm thử Duration (1–672 giờ), One-time và Permanent (`d = 0`), mã 9 chữ số có số 0 đầu và trường hợp phải lặp.
3. **01:50–03:05 · Đồng bộ và xác minh log** (§4). Đọc từ cũ đến mới, tăng `start_idx` theo `returned_count` đến khi hết `HAS_MORE`. Với mỗi bản ghi 20 byte, so 8 byte đầu của `SHA-256(hash_trước || 12 byte đầu bản ghi)` với `chain_hash`. Bắt đầu từ 8 byte 0 hoặc anchor khi bộ đệm quay vòng, giữ hash qua các trang. Test log rỗng, 50 log/9 trang, ghi lần 201 còn 200 log và cảnh báo khi sửa 1 byte.
4. **03:05–04:00 · UI và chạy thử**. Màn **Tạo PIN** cho chọn loại, giờ bắt đầu, thời lượng nếu cần và hiển thị đủ 9 số. Màn **Nhật ký** có nút đồng bộ, thời gian, sự kiện, kết quả và trạng thái xác minh. Dành 15 phút cuối chạy `flutter analyze`, `flutter test` trong `app/` và demo cả log hợp lệ lẫn log lỗi.

## Điều kiện xác nhận khớp JSON

[JSON hiện có](tests/vectors/ble_v1_test_vectors.json) dùng TOTP và log 12 byte, 8 bản ghi/trang. Bộ `tests/vectors/crypto_vectors_v1.json` theo §9 chưa có. Trong lúc chờ TV4, dùng dữ liệu kiểm thử cố định trong `app/test/`. Chỉ xác nhận khớp khi test Dart đối chiếu đúng từng byte của `K_PIN`, PIN, `PinHash_8B` và chuỗi hash với bộ JSON mới.
