# Bàn giao TV2 — Flutter Owner App (`tv2-flutter-app`)

## Đã xong
- Time-PIN, Nhật ký và hash chain khớp từng byte với `tests/vectors/crypto_vectors_v1.json` của TV4, kể cả khung Mode B (`app/lib/crypto/ble_frame.dart`).
- Ghép đôi và huỷ ghép đôi với khóa giả theo SPEC §3 (bond OS, `CMD_PROVISION_INIT`, `CMD_PROVISION_CONFIRM`, `CMD_UNPAIR`). Seed lưu bằng `flutter_secure_storage`, không in ra log hay UI. Sổ khách mã hoá AES-256-GCM.
- **`RESP_ERR` 2 byte** theo firmware: `01 FF 02 02 ref_opcode err_code` (`BleRespErr`).
- **`CMD_GET_LOGS` Mode B** (vector_05) qua `LockClient` (`app/lib/lock/lock_client.dart`): mỗi lệnh mở một `CMD_HELLO` mới vì firmware xoá nonce sau mỗi lệnh. App giữ khóa BLE (seed demo hoặc seed đã ghép).
- **Banner "Đồng hồ của khóa bị sai giờ"** khi `rtc_trusted=false`; khóa giả có nút "Thử tháo pin đồng hồ" (ghi bản ghi `0x08`).
- **Nút "Đồng bộ giờ"** gửi `CMD_SYNC_TIME` Mode B (vector_03), đọc `RESP_OK` để hiện trạng thái khóa, pin và giờ trên khóa (thẻ "Tình trạng khóa" dưới danh sách nhật ký).
- **Cờ build DEMO** (`app/lib/demo_mode.dart`): khóa giả và các nút demo chỉ có khi build với `--dart-define=DEMO=true`. Mặc định app chỉ dùng BLE thật. Test bật cờ trong `test/flutter_test_config.dart`. `flutter analyze` sạch, 134 test qua.

## Chạy demo
- Demo (khóa giả, nút "Thử khách mở khóa", "Thử sửa nhật ký", "Thử tháo pin đồng hồ"): `cd app && flutter run --dart-define=DEMO=true`. Bản build cũng thêm cờ này, ví dụ `flutter build apk --dart-define=DEMO=true`. Bản thật: `flutter run` không cờ. Chưa có BLE thật nên Nhật ký và Ghép đôi sẽ báo lỗi.

## Còn dở
- Thu hồi PIN (`CMD_BLACKLIST_PIN`, vector_04), đánh dấu đã thu hồi trong sổ khách.
- Mở khóa từ điện thoại (`CMD_UNLOCK`, vector_02) và đổi PIN chủ (`CMD_CHANGE_MASTER_PIN`, vector_04), có xác nhận trước khi gửi.
- BLE thật (`flutter_blue_plus`): quét, bond, `RX_CMD`/`TX_RESP`, MTU 247, cắt khung, xoá bond OS khi huỷ ghép đôi.

## Quyết định và lý do
- App theo firmware ở 3 chỗ lệch SPEC §3.3 (firmware và vector đã có, sửa SPEC rẻ hơn sửa firmware), chờ nhóm chốt:
  1. Metadata `RESP_LOGS`: firmware `total_logs | start_idx | count | reserved`, SPEC ghi `returned_count | oldest_log_id`.
  2. `RESP_ERR`: firmware 2 byte `ref_opcode | err_code`, SPEC ghi 1 byte.
  3. `CMD_SYNC_TIME`: firmware và vector_03 dùng 6 byte (`unix_utc` u32LE + `tz_offset_min` i16LE), SPEC chỉ ghi 4 byte.
- Transport chỉ chuyển khung thô (`command(frame)`); mã hoá và kiểm MAC nằm ở `LockClient`/`PairingService`, nên thêm BLE thật chỉ cần thay transport.

## Bước tiếp theo
1. Báo nhóm 3 chỗ lệch SPEC ở trên. Làm thu hồi PIN, rồi mở khóa và đổi PIN chủ, đều dùng `LockClient.sendForOk` và thử bằng khóa giả + vector.
2. Viết transport BLE thật, rồi thử cùng TV4 với ESP32. Luôn chạy `flutter analyze` và `flutter test` trong `app/`.
