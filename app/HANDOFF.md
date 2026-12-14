# Bàn giao TV2 — Flutter Owner App (`tv2-flutter-app`)

## Đã xong
- Tạo Time-PIN, đồng bộ Nhật ký và kiểm hash chain; khớp từng byte với `tests/vectors/crypto_vectors_v1.json` của TV4, kể cả khung Mode B (`app/lib/crypto/ble_frame.dart`).
- Ghép đôi và huỷ ghép đôi với khóa giả theo SPEC §3: bond do hệ điều hành hỏi passkey, `CMD_PROVISION_INIT` rỗng, `CMD_PROVISION_CONFIRM`, `CMD_UNPAIR`. Lỗi ở bước xác nhận thì xoá seed. Ghép với khóa giả có cờ `lock.source.v1`, mở lại app vẫn khôi phục được.
- `master_seed` và `device_id` lưu bằng `flutter_secure_storage`, không bao giờ in ra log hay UI. Chưa ghép đôi thì dùng seed demo (Mô phỏng).
- Sổ khách `issued_pins.json` mã hoá AES-256-GCM, khoá nằm trong secure storage; Nhật ký hiện tên khách theo `pin_short_id`.
- Nhật ký có tên sự kiện thân thiện và cảnh báo (tạm khóa, lệnh lạ, sai giờ, cửa mở bất thường). Mã sự kiện và `batt_mv` chỉ hiện ở chế độ demo.
- `RESP_LOGS` theo bố cục firmware. `flutter analyze` sạch, 109 test qua.

## Còn dở
- `RESP_ERR` 2 byte (`ref_opcode | err_code`) như firmware; SPEC, app và khóa giả đang dùng 1 byte.
- `CMD_GET_LOGS` Mode B (khóa giả hiện trả payload đã giải mã).
- Banner đồng hồ sai giờ (`rtc_trusted=false`) và nút giả lập tháo pin RTC trên khóa giả.
- `CMD_SYNC_TIME` và đọc `RESP_OK` (pin, giờ khóa).
- Thu hồi PIN (`CMD_BLACKLIST_PIN`), mở khóa từ điện thoại (`CMD_UNLOCK`), đổi PIN chủ (`CMD_CHANGE_MASTER_PIN`).
- BLE thật (`flutter_blue_plus`): quét, bond, `RX_CMD`/`TX_RESP`, MTU 247, xoá bond OS khi huỷ ghép đôi.

## Quyết định và lý do
- App theo firmware ở 2 chỗ lệch SPEC: metadata `RESP_LOGS` (đã làm; SPEC ghi `returned_count | oldest_log_id`, bản cũ ở `app/backup/`) và `RESP_ERR` 2 byte (chưa làm). Lý do: firmware và vector_05 đã có, sửa SPEC rẻ hơn sửa firmware. Chờ nhóm chốt.
- Transport chỉ chuyển khung thô; mã hoá và kiểm MAC nằm ở `PairingService`, nên thêm BLE thật chỉ cần thay transport.
- Huỷ ghép đôi giữ khoá sổ khách để danh sách khách còn sau khi ghép lại.

## Bước tiếp theo
1. Hỏi nhóm chốt `RESP_LOGS` và `RESP_ERR`, rồi sửa SPEC hoặc app.
2. Làm `RESP_ERR` 2 byte và `GET_LOGS` Mode B; sau đó banner sai giờ và `SYNC_TIME`.
3. Thu hồi PIN, mở khóa, đổi PIN chủ, đều thử bằng khóa giả và vector.
4. Viết transport BLE thật, rồi thử cùng TV4 với ESP32. Luôn chạy `flutter analyze` và `flutter test` trong `app/`.
