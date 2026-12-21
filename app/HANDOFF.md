# Bàn giao TV2 — Flutter Owner App (`feature/app_integration`)

## Đã xong
- Time-PIN, Nhật ký, hash chain và khung Mode B khớp từng byte với `tests/vectors/crypto_vectors_v1.json`. Ghép đôi/huỷ ghép đôi theo SPEC §3, seed trong `flutter_secure_storage`, sổ khách mã hoá AES-256-GCM.
- `LockClient` (`lib/lock/lock_client.dart`): mỗi lệnh Mode B mở một `CMD_HELLO` mới, kiểm `RESP_OK` đúng opcode. Có `CMD_GET_LOGS` (vector_05), `CMD_SYNC_TIME` (vector_03), `CMD_BLACKLIST_PIN` (vector_04), `CMD_UNLOCK` (vector_02), `CMD_CHANGE_MASTER_PIN` (vector_04), `RESP_ERR` 2 byte.
- **Tab Khóa (quản lý khóa):** danh sách khóa đã ghép; chạm để chọn khóa đang dùng (PIN, sổ khách, nhật ký đổi theo); đổi tên (1–32 ký tự); huỷ ghép từng khóa; vẫn quét để ghép thêm khóa. Chip trên cùng hiện tên khóa đang dùng khi có từ 2 khóa.
  - `CredentialStore` v2: mỗi khóa một `lock.<device_id>.master_seed.v2`, danh sách `locks.v2` (tên, BLE remote id, cờ mock; không có bí mật), `locks.active.v2`. Ghi seed trước danh sách, xoá seed trước danh sách. Dữ liệu v1 (một khóa) tự chuyển sang v2 lần đọc đầu.
  - Sổ khách: một file cho mọi khóa, mỗi khóa chỉ thấy PIN có `pin_short_id` khớp `K_PIN` của nó (không thu hồi nhầm khóa).
  - Huỷ ghép khóa không đang dùng: app chuyển sang khóa đó để gửi `CMD_UNPAIR`, xong quay lại khóa cũ. `LockLink.useLock` trỏ BLE transport vào đúng khóa.
- **Mở khóa / Đổi PIN chủ** (thẻ "Điều khiển <khóa>" trên tab Khóa), đều hỏi xác nhận:
  - Mở khóa: `CMD_UNLOCK` = `01 00 00 00`. `ERR_MOTOR_JAM` báo "Chốt cửa bị kẹt".
  - Đổi PIN chủ: nhập 2 lần (6 số, ẩn), gửi `CMD_CHANGE_MASTER_PIN` = `0x06 || 6 số ASCII` (7 byte). `ERR_STORAGE_FAIL` báo PIN chủ cũ vẫn dùng được. Không hiện lại PIN.
- **Góp ý TV4 (`TV4_FEEDBACK.md`):**
  - §1 ý 1–3: giữ như app đang làm. §1 ý 4: CHANGE_MASTER_PIN 7 byte (đã làm). UNLOCK 4 byte, BLACKLIST 12 byte: đúng.
  - §2.1: mỗi lần trao đổi giữ một kết nối (HELLO→lệnh Mode B, mọi trang GET_LOGS, cả lượt ghép đôi) rồi chủ động ngắt (`LockLink.endSession`).
  - §2.2: huỷ ghép kiểm `RESP_OK` trước, rồi xoá seed, rồi xoá bond OS (`removeBond`, chỉ Android). Không xoá được bond (iOS, khóa ngoài tầm): hiện thẻ nhắc "Cài đặt Bluetooth → Quên thiết bị".
  - §2.3: đã có từ trước (MTU 247; chỉ cắt khung 2 byte khi MTU < 185).
  - §2.4: trình tự thử trên board ở mục "Bước tiếp theo".
- Giao diện: bỏ thẻ "Chi tiết kỹ thuật" và dòng "Mã bảo mật…"; viết lại chữ cho dễ hiểu. Nhật ký phân trang "Mục 7–10 / 10". Tạo PIN: thời hạn nhập theo giờ, 1–672; giờ bắt đầu nhập 3 ô giờ : phút : giây (bỏ mặt đồng hồ), kèm dòng "Khóa tính theo giờ: PIN có hiệu lực từ HH:00:00" vì Time-PIN chỉ mã hoá giờ UTC (`T = floor(s/3600)`), phút/giây không đổi mã.
- Khóa giả có thêm `SmartLock-D5E6` (mã ghép 275064) ở chế độ cài đặt để demo ghép 2 khóa; công tắc demo `motorJammed`, `masterPinStorageFails`.
- `flutter analyze` sạch, 194 test qua.

## Chạy demo
- `cd app && flutter run --dart-define=DEMO=true` (khóa giả + nút demo). Không cờ: chỉ BLE thật.

## Còn dở
- Không có cờ DEMO thì app dùng `FlutterBlueLockTransport` (qua `BleRadio` / `FlutterBlueRadio`): quét tên `SLOCK-XXXX` + service UUID, rồi mở liên kết tuần tự connect (không xin MTU) → bond/mã hoá → discoverServices → notify `TX_RESP` → MTU 247 → mới gửi lệnh; mỗi bước có timeout, lỗi ghi rõ bước (`BleLinkStep`), test ở `test/ble_link_test.dart`. Chưa thử với ESP32; iOS không có API bond nên ghép đôi xảy ra ở bước notify. Trước mỗi lần quét, `BleReadiness` kiểm tra theo thứ tự: Bluetooth bật → quyền Thiết bị lân cận (Android 12+) hoặc Vị trí (Android 11 trở xuống) → Vị trí bật (chỉ Android 11 trở xuống; Android 12+ quét với `androidCheckLocationServices: false`). Mỗi trường hợp báo một câu ở tab Khóa, kèm nút mở Cài đặt khi cần. Kênh native `smart_lock_owner/ble_ready` nằm trong `MainActivity.kt`, không dùng `permission_handler`. Remote id đã được lưu khi ghép đôi; khóa ghép bằng bản cũ (v1) chưa có, khi đó transport tìm lại bằng quét khóa `PROVISIONED_NORMAL` (với nhiều khóa có thể chọn nhầm). iOS chưa có `NSBluetoothAlwaysUsageDescription`.
- `flutter_blue_plus` 2.x: giấy phép miễn phí chỉ cho cá nhân/giáo dục/phi lợi nhuận (`BleConfig.fbpLicense = License.nonprofit`), có gửi telemetry lúc build. Dùng thương mại phải mua giấy phép.
- Khóa giả tự đóng chốt ngay sau `RESP_OK` của lệnh mở; chưa rõ firmware đóng lại sau bao lâu để hiển thị trạng thái.

## Quyết định chờ nhóm chốt
- App theo firmware ở 3 chỗ lệch SPEC §3.3: metadata `RESP_LOGS`, `RESP_ERR` 2 byte, `CMD_SYNC_TIME` 6 byte (TV4 §1 đồng ý giữ).
- Huỷ ghép khi không liên lạc được với khóa: app vẫn quên khóa (có cảnh báo đặt lại khóa trên cửa). TV4 §2.2 nói xoá seed *sau* `RESP_OK`; nếu nhóm muốn giữ seed khi khóa không trả lời thì đổi trong `PairingService.unpair`.

## Bước tiếp theo
1. Nối `FlutterBlueLockTransport` vào `app_setup.dart`/`main.dart` khi không có cờ DEMO; gọi `useLock(lockId)` theo khóa đang dùng lúc mở app.
2. Thử cùng TV4 trên board theo đúng trình tự §2.4: Setup Mode (passkey trên OLED) → Provision → Sync Time → Unlock → Get Logs → Blacklist PIN → Unpair → Re-Provision. Thêm Đổi PIN chủ rồi thử PIN mới trên bàn phím.
3. Luôn chạy `flutter analyze` và `flutter test` trong `app/`.
