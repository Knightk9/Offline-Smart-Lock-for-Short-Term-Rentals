# Member 2 — Flutter Owner App trong 4 giờ

Mục tiêu demo offline bằng khóa giả trong `app/`. App đã có ghép đôi và huỷ ghép đôi với khóa giả theo luồng SPEC §3 (bonding, `CMD_PROVISION_INIT`, `CMD_PROVISION_CONFIRM`, `CMD_UNPAIR`); BLE thật chưa có. [SPEC.md](SPEC.md) đang ở trạng thái `DRAFT`. Theo README, chỉ bắt đầu sửa mã nguồn khi SPEC được duyệt (`APPROVED`).

## Lịch triển khai

1. **00:00–00:30 · Khung Flutter và transport** (§3). Tạo `app/`, định nghĩa `LockTransport` với `hello()` và `getLogs(startIdx, maxCount)`. Dùng `MockLockTransport` trong bộ nhớ để mô phỏng `RESP_NONCE` có `anchor_chain_hash` và `RESP_LOGS` có metadata 6 byte, tối đa 6 bản ghi/trang. Đọc số nguyên trong payload theo little-endian.
2. **00:30–01:50 · Time-PIN** (§2, §8). Viết `generateOfflinePin` bằng Dart và PointyCastle. Dẫn xuất `K_PIN` bằng HKDF-SHA256 với `device_id` big-endian. Dùng giờ UTC, AuthTag 17 bit, Feistel 30 bit (15 + 15, 6 vòng) và cycle-walking. Kiểm thử Duration (1–672 giờ), One-time và Permanent (`d = 0`), mã 9 chữ số có số 0 đầu và trường hợp phải lặp.
3. **01:50–03:05 · Đồng bộ và xác minh log** (§4). Đọc từ cũ đến mới, tăng `start_idx` theo `returned_count` đến khi hết `HAS_MORE`. Với mỗi bản ghi 20 byte, so 8 byte đầu của `SHA-256(hash_trước || 12 byte đầu bản ghi)` với `chain_hash`. Bắt đầu từ 8 byte 0 hoặc anchor khi bộ đệm quay vòng, giữ hash qua các trang. Test log rỗng, 50 log/9 trang, ghi lần 201 còn 200 log và cảnh báo khi sửa 1 byte.
4. **03:05–04:00 · UI và chạy thử**. Màn **Tạo PIN** cho chọn loại, giờ bắt đầu, thời lượng nếu cần và hiển thị đủ 9 số. Màn **Nhật ký** có nút đồng bộ, thời gian, sự kiện, kết quả và trạng thái xác minh. Dành 15 phút cuối chạy `flutter analyze`, `flutter test` trong `app/` và demo cả log hợp lệ lẫn log lỗi.

## Điều kiện xác nhận khớp JSON

**Đã đối chiếu** với [`tests/vectors/crypto_vectors_v1.json`](tests/vectors/crypto_vectors_v1.json) của TV4 (§9). `app/test/crypto_vectors_test.dart` đọc trực tiếp file này và báo lỗi nếu thiếu. Test khớp từng byte `K_ENC`, `K_MAC`, `K_PIN`, PIN và số vòng cycle-walking (vector 07–10), `PinHash_8B`, hash thu hồi (vector 04) và chuỗi hash log (vector 05, 12, gồm cả trường hợp bị sửa).

Chưa khớp trong SPEC: metadata 6 byte của `RESP_LOGS`. SPEC §3.3 ghi `total_logs || returned_count || oldest_log_id || reserved`, còn firmware (`sl_ble_proto.c`) và vector_05 dùng `total_logs || start_idx || count || reserved`. **App đã theo bố cục của firmware và vector_05** (bản parser theo SPEC cũ nằm ở `app/backup/`, không commit); chờ nhóm chốt để sửa SPEC. Một chỗ lệch nữa: firmware gửi `RESP_ERR` 2 byte (`ref_opcode || err_code`), SPEC và app ghi 1 byte `err_code`.

## Việc còn lại (theo thứ tự trong HANDOFF.md)

1. Chốt bố cục metadata `RESP_LOGS` với TV4 rồi sửa SPEC hoặc app cho khớp.
2. **(B) Cảnh báo đồng hồ khóa:** đọc `rtc_trusted` trong `RESP_NONCE`; nếu `false` thì hiện banner sai giờ. Khóa giả thêm nút giả lập tháo pin RTC. Ước lượng: vừa.
3. **(C) Đồng bộ giờ:** nút gửi `CMD_SYNC_TIME (0x21)` Mode B, đọc `RESP_OK` (pin, giờ khóa), tắt banner B. Test theo vector_03. Ước lượng: lớn.
4. Viết transport BLE thật (`flutter_blue_plus`) theo giao diện `LockTransport`, dùng lại `BleFrameCodec` cho mọi lệnh Mode B.
5. Cùng TV4 thử ghép đôi, huỷ ghép đôi và ghép lại trên Android với ESP32 thật, rồi mới thử thu hồi PIN qua BLE.
