# Bàn giao TV2 — Flutter Owner App (`tv2-flutter-app`)

## Đã xong
- Time-PIN, Nhật ký, hash chain và khung Mode B khớp từng byte với `tests/vectors/crypto_vectors_v1.json`. Ghép đôi/huỷ ghép đôi theo SPEC §3, seed trong `flutter_secure_storage`, sổ khách mã hoá AES-256-GCM.
- `LockClient` (`lib/lock/lock_client.dart`): mỗi lệnh Mode B mở một `CMD_HELLO` mới. Có `CMD_GET_LOGS` (vector_05), `CMD_SYNC_TIME` (vector_03), `RESP_ERR` 2 byte, banner đồng hồ sai giờ.
- **Chưa ghép đôi, không cờ DEMO:** Tạo PIN và Nhật ký hiện "Cần ghép đôi với khóa trước", nút Tạo PIN bị khoá (không tạo PIN bằng seed demo).
- **Thu hồi PIN:** "Sổ khách" trên màn Tạo PIN, nút "Thu hồi" (có hỏi lại) gửi `CMD_BLACKLIST_PIN` = `pin_hash 8B + expire_hour_utc` (vector_04), đánh dấu "Đã thu hồi" khi khóa trả `RESP_OK`. `expire_hour_utc`: thời hạn = bắt đầu + thời lượng, một lần = bắt đầu + 24, vĩnh viễn = `0xFFFFFFFF`. Khóa giả giữ Blacklist 32 mục, ghi log `0x07`, từ chối PIN đã thu hồi.
- **Khung BLE thật** `FlutterBlueLockTransport` (`lib/transport/flutter_blue_lock_transport.dart`): quét theo service UUID, kết nối MTU 247, ghi `RX_CMD`, nhận `TX_RESP`, cắt/ghép khung 2 byte khi MTU < 185 (`ble_chunking.dart`, test bằng vector_06). UUID, tiền tố tên `SLOCK-`, MTU, timeout ở `lib/transport/ble_config.dart`. Android khai báo `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT` (và quyền cũ tới API 30).
- `flutter analyze` sạch, 155 test qua.

## Chạy demo
- `cd app && flutter run --dart-define=DEMO=true` (khóa giả + nút demo). Không cờ: chỉ BLE thật.

## Còn dở
- `FlutterBlueLockTransport` **chưa nối vào app** (vẫn dùng `BleUnavailableTransport`) và chưa thử với ESP32. Chưa lưu `remoteId` của khóa cùng seed; hiện tìm lại bằng quét khóa ở trạng thái `PROVISIONED_NORMAL`. iOS chưa có `NSBluetoothAlwaysUsageDescription`.
- `flutter_blue_plus` 2.x: giấy phép miễn phí chỉ cho cá nhân/giáo dục/phi lợi nhuận (`BleConfig.fbpLicense = License.nonprofit`), có gửi telemetry lúc build. Dùng thương mại phải mua giấy phép.
- Mở khóa (`CMD_UNLOCK`, vector_02) và đổi PIN chủ (`CMD_CHANGE_MASTER_PIN`, vector_04).

## Quyết định chờ nhóm chốt
- App theo firmware ở 3 chỗ lệch SPEC §3.3: metadata `RESP_LOGS`, `RESP_ERR` 2 byte, `CMD_SYNC_TIME` 6 byte.

## Bước tiếp theo
1. Nối `FlutterBlueLockTransport` vào `app_setup.dart`/`main.dart` khi không có cờ DEMO, lưu `remoteId` khi ghép đôi, thử cùng TV4 trên board.
2. Làm mở khóa và đổi PIN chủ bằng `LockClient.sendForOk`. Luôn chạy `flutter analyze` và `flutter test` trong `app/`.
