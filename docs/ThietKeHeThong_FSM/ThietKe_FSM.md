# THIẾT KẾ MÁY TRẠNG THÁI HỮU HẠN (FSM — `lock_fsm`)

* **Dự án:** Khóa Cửa Thông Minh Ngoại Tuyến cho Lưu Trú Ngắn Hạn (*Offline Smart Lock for Short-Term Rentals*)
* **Phân hệ:** Điều khiển Lõi & Máy Trạng Thái Hữu Hạn (Thành viên 3)
* **Mức độ bảo mật:** `RED`
* **Tài liệu tham chiếu:**
  * `SPEC.md` v1.0 (§3, §4, §5, §6) & `quyet_dinh_chot_spec_v1.md` v1.0
  * `docs/PhanCung_ThuVienDriver/ThuVienDriver_GiaoTiepAPIHAL.md` (`sl_hal.h`)
  * `firmware/components/sl_sec/include/` (`sl_types.h`, `sl_offline_pin.h`, `sl_ble_proto.h`, `sl_ble_gatt.h`, `sl_storage.h`)
  * `rule.md` (MISRA-C:2004 Subset — §3, §6) & `docs/misra_deviations.md`

---

## 1. Tổng Quan Tập Trạng Thái & Quy Ước Thiết Kế

Máy trạng thái lõi `lock_fsm` được thiết kế theo mô hình **Moore/Mealy lai tất định (Deterministic FSM)** với đúng **7 trạng thái vận hành chốt cứng** theo `SPEC.md` §6, kèm một pha khởi tạo hệ thống (`BOOT_INIT`) chạy một lần khi cấp nguồn hoặc thức dậy từ Deep-sleep:

| Mã Enum đề xuất          | Tên trạng thái (`SPEC.md`) | Vai trò cốt lõi                                                                                                                                                                                                                                                    |
| :--------------------------- | :------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SL_STATE_SLEEP`           | `SLEEP`                       | Ngủ sâu tiết kiệm năng lượng (Deep-sleep), chỉ chờ đánh thức từ phím TTP229 (`GPIO 26`) hoặc nút Setup (`GPIO 36`).                                                                                                                               |
| `SL_STATE_INPUT`           | `INPUT`                       | Đã thức dậy, bật quảng bá BLE (cửa sổ `30s`), tiếp nhận chuỗi phím số từ TTP229 (tối đa `9` chữ số + `#`, `*` xóa, timeout `10s`).                                                                                                      |
| `SL_STATE_VERIFY`          | `VERIFY`                      | Kiểm tra toàn vẹn DS3231 (`RTC_TAMPER`), phân luồng `6` số (Master PIN) hoặc `9` số (Offline Time-PIN), cập nhật bộ đếm lỗi / Lockout và ghi Audit Log.                                                                                          |
| `SL_STATE_UNLOCK`          | `UNLOCK`                      | Kích hoạt mở chốt (MOSFET + TB6612FNG + N20), giám sát Reed Switch (`50 ms` debounce), đếm ngược **Auto-Relock `5s`** sau khi cửa khép kín rồi đóng chốt lại.                                                                             |
| `SL_STATE_LOCKOUT`         | `LOCKOUT`                     | Khóa tạm thời bàn phím (`60s` ở đợt đầu, `300s` từ đợt thứ 2 liên tiếp), phát âm cảnh báo; vẫn cho phép chủ nhà mở khóa hoặc gỡ khóa qua BLE (`CMD_UNLOCK`).                                                                       |
| `SL_STATE_SETUP_PROVISION` | `SETUP_PROVISION`             | Chế độ ghép nối ban đầu (nhấn giữ nút Setup mặt trong `3s` hoặc khóa chưa có `Master_Seed`): quảng bá `StateFlag = 0x00`, hiển thị Passkey 6 số trên OLED, trao đổi `Master_Seed` + `CMD_PROVISION_CONFIRM`.                         |
| `SL_STATE_BLE_SYNC`        | `BLE_SYNC`                    | Phiên kết nối BLE đã xác thực với Flutter Owner App (`LE SC + ENC_MITM`): trao đổi `CMD_HELLO`/`RESP_NONCE` và xử lý các lệnh quản trị Mode B (`UNLOCK`, `SYNC_TIME`, `GET_LOGS`, `CHANGE_MASTER_PIN`, `BLACKLIST_PIN`, `UNPAIR`). |

> **Nguyên tắc an toàn bắt buộc (Fail-Safe Default):** Mọi biến kết quả xác thực (`allow_unlock`) luôn khởi tạo bằng `false`; mọi nhánh `default:` trong `switch (ctx->state)` đều xóa sạch bộ đệm PIN, đóng chốt an toàn (nếu cần), ghi log lỗi nội bộ và đưa FSM về `SL_STATE_SLEEP` hoặc `SL_STATE_INPUT`.

---

## 2. Sơ Đồ Chuyển Trạng Thái Tổng Thể (Top-Level FSM)

```mermaid
stateDiagram-v2
    [*] --> BOOT_INIT: Cấp nguồn / Wakeup từ Deep-sleep

    BOOT_INIT --> SETUP_PROVISION: Chưa Provisioned\nhoặc Giữ nút Setup >= 3s
    BOOT_INIT --> LOCKOUT: Còn thời gian Lockout\n(now_utc < lockout_until_utc)
    BOOT_INIT --> INPUT: Đã Provisioned & Wakeup bởi phím\n(Bật BLE Adv 30s)
    BOOT_INIT --> SLEEP: Đã Provisioned & Không có tác vụ

    SLEEP --> BOOT_INIT: EXT0/EXT1 (TTP229 SDO)\nhoặc Nút Setup

    INPUT --> INPUT: Nhấn '0'..'9' (len < 9)\nhoặc '*' (Xóa buffer)
    INPUT --> VERIFY: Nhấn '#' (Xác nhận PIN)
    INPUT --> BLE_SYNC: Owner App kết nối BLE\n(LE SC + ENC_MITM thành công)
    INPUT --> SETUP_PROVISION: Giữ nút Setup mặt trong >= 3s
    INPUT --> SLEEP: Hết timeout 10s không phím\n& Hết BLE Adv 30s (Cửa đã khóa)

    VERIFY --> UNLOCK: Master PIN (6d) đúng\nhoặc Offline PIN (9d) hợp lệ
    VERIFY --> LOCKOUT: Sai liên tiếp đủ 5 lần\n(Đợt 1: 60s, Đợt >=2: 300s)
    VERIFY --> INPUT: Sai PIN / Sai độ dài / Hết hạn /\nBlacklist / RTC_TAMPER (chưa đủ 5 lần)

    UNLOCK --> SLEEP: Cửa khép kín + Hết 5s Auto-Relock\n-> Đóng chốt xong & Không có BLE
    UNLOCK --> INPUT: Đóng chốt xong nhưng còn BLE Adv\nhoặc có phím mới
    UNLOCK --> BLE_SYNC: Owner App kết nối trong lúc mở

    LOCKOUT --> INPUT: Hết thời gian khóa (60s / 300s)\n(Vẫn giữ lockout_stage cho đợt kế)
    LOCKOUT --> BLE_SYNC: Owner App kết nối BLE\n(Cho phép CMD_UNLOCK gỡ Lockout)

    SETUP_PROVISION --> INPUT: Hoàn tất CMD_PROVISION_CONFIRM\n(Lưu Master_Seed & Keys thành công)
    SETUP_PROVISION --> SLEEP: Hết timeout 120s không ghép nối\nhoặc Hủy / Lỗi nghiêm trọng

    BLE_SYNC --> UNLOCK: Nhận CMD_UNLOCK hợp lệ\n(Ghi Log 0x01 + Reset Lockout)
    BLE_SYNC --> SETUP_PROVISION: Nhận CMD_UNPAIR hợp lệ\n(Gửi RESP_OK -> 150-200ms -> Wipe)
    BLE_SYNC --> LOCKOUT: Ngắt kết nối BLE khi Lockout\nvẫn còn hiệu lực
    BLE_SYNC --> INPUT: Ngắt kết nối BLE bình thường\nhoặc >= 3 lỗi HMAC (ERR_RATE_LIMITED)
```

---

## 3. Sơ Đồ Chi Tiết Các Phân Luồng Nghiệp Vụ Quan Trọng

### 3.1 Phân Luồng Xác Minh Bên Trong Trạng Thái `VERIFY`

```mermaid
flowchart TD
    V_START["Vào trạng thái VERIFY\n(Có pin_buf và pin_len)"] --> V_RTC["Bước 1: Kiểm tra RTC_TAMPER\n(I2C ACK + OSF == 0 + Watermark)"]
    V_RTC --> V_LEN{"Kiểm tra độ dài pin_len"}

    V_LEN -->|"pin_len == 6"| V_M["Gọi sl_master_pin_verify()\nPBKDF2-HMAC-SHA256 10.000 vòng\n(Chạy cả khi rtc_trusted == false)"]
    V_LEN -->|"pin_len == 9"| V_O["Gọi sl_pin_verify()\nPha 1: B -> U -> W\nPha 2: Feistel 24h (nếu rtc_trusted == true)"]
    V_LEN -->|"Khác 6 và 9"| V_BADLEN["Từ chối (Không Decoy PIN)\nTăng failed_attempts"]

    V_M -->|"SL_OK"| V_OK_M["Reset failed_attempts & lockout_stage\nGhi Log 0x03 (MASTER_PIN_UNLOCK)"]
    V_O -->|"SL_OK"| V_OK_O["Reset failed_attempts & lockout_stage\nGhi Log 0x02 (PIN_UNLOCK + pin_short_id)\nCập nhật last_valid_utc (nếu RTC OK)"]

    V_M -->|"SL_ERR_LOCKED_OUT"| V_LOCK["Chuyển sang LOCKOUT"]
    V_O -->|"SL_ERR_LOCKED_OUT"| V_LOCK

    V_M -->|"SL_ERR_AUTH_FAIL"| V_FAIL["Ghi Log 0x04 (PIN_FAIL)\nOLED báo lỗi + Bíp lỗi + LED Đỏ"]
    V_O -->|"AUTH_FAIL / EXPIRED /\nBLACKLISTED / REPLAY /\nRTC_TAMPER"| V_FAIL
    V_BADLEN --> V_FAIL

    V_FAIL --> V_CHK_CNT{"Đạt 5 lần sai\nliên tiếp?"}
    V_CHK_CNT -->|"Có"| V_TRIG["Kích hoạt Lockout lũy tiến\n(Stage 1: 60s, Stage >=2: 300s)\nGhi Log 0x05 (LOCKOUT_TRIGGERED)"]
    V_CHK_CNT -->|"Chưa"| V_ZERO_IN["Zeroize pin_buf\nQuay về INPUT"]

    V_TRIG --> V_ZERO_LK["Zeroize pin_buf\nChuyển sang LOCKOUT"]
    V_OK_M --> V_ZERO_UN["Zeroize pin_buf\nChuyển sang UNLOCK"]
    V_OK_O --> V_ZERO_UN
```

### 3.2 Chu Trình Đóng/Mở Chốt (`UNLOCK`), Auto-Relock 5s & Cảnh Báo Cạy Cửa

```mermaid
flowchart TD
    U_IN["Vào UNLOCK\n(Từ PIN hoặc CMD_UNLOCK)"] --> U_ACT["Gọi sl_hal_lock_unlock()\n(Bật IRF9540N -> TB6612FNG mở chốt -> Cắt nguồn)"]
    U_ACT --> U_CHK{"Mở chốt thành công?"}
    U_CHK -->|"Lỗi kẹt cơ khí"| U_JAM["Báo lỗi MOTOR_JAM (0x07)\nLED Đỏ + 3 bíp dài -> Về INPUT"]
    U_CHK -->|"ESP_OK"| U_FEED["LED Xanh + 1 bíp dài\nOLED: 'UNLOCKED'"]

    U_FEED --> U_REED{"Đọc sl_hal_door_is_closed()\n(Debounce 50 ms)"}
    U_REED -->|"Cửa đang MỞ (false)"| U_WAIT_OPEN["Reset bộ đếm Auto-Relock\nChờ cửa khép lại\n(Cảnh báo nếu mở quá lâu)"]
    U_WAIT_OPEN --> U_REED

    U_REED -->|"Cửa đang ĐÓNG (true)"| U_CNT["Đếm bộ định thời 5 giây\n(5.000 ms liên tục cửa đóng)"]
    U_CNT -->|"Cửa bị mở lại trước 5s"| U_WAIT_OPEN
    U_CNT -->|"Đủ 5.000 ms"| U_LOCK["Gọi sl_hal_lock_lock()\n(Bật IRF9540N -> Đẩy chốt -> Cắt nguồn)"]
    U_LOCK --> U_DONE["LED tắt + OLED: 'LOCKED'\nCập nhật sl_ble_set_runtime_state(0)\n-> Chuyển SLEEP / INPUT"]
```

> **Giám sát `DOOR_FORCED_OPEN` (`0x09`):** Khi hệ thống đang ở trạng thái chốt đã khóa (`bolt_unlocked == false`, ví dụ trong `INPUT`, `LOCKOUT` hoặc `BLE_SYNC`) mà `sl_hal_door_is_closed()` chuyển từ `true` sang `false` (đã qua lọc debounce `50 ms`), FSM lập tức ghi sự kiện `SL_LOG_EVT_DOOR_FORCED_OPEN (0x09)` vào Audit Log, hiển thị cảnh báo lên OLED và kích hoạt còi báo động (`sl_hal_buzzer_beep`).

### 3.3 Chu Trình Ghép Nối Ban Đầu (`SETUP_PROVISION`)

```C++
sequenceDiagram
    participant Owner as Chủ nhà / Flutter App
    participant FSM as ESP32 lock_fsm
    participant GATT as sl_ble_gatt (NimBLE)
    participant PROTO as sl_ble_proto
    participant HAL as sl_hal (OLED/NVS)

    Note over FSM: Kích hoạt khi Chưa Provisioned hoặc Giữ nút Setup >= 3s
    FSM->>PROTO: sl_ble_set_provision_state(dev_id, setup_mode=true, provisioned=false)
    FSM->>GATT: Bật BLE Advertising (Mfg Data: 0xFFFF || 0x00)
    FSM->>HAL: OLED "SETUP MODE - PAIR"

    Owner->>GATT: Kết nối BLE + Yêu cầu Pairing (LE SC)
    GATT->>HAL: on_passkey_display(passkey_6d) -> sl_hal_oled_show_passkey()
    Owner->>GATT: Nhập Passkey 6 số trên điện thoại (Xác thực ENC_MITM)

    Owner->>PROTO: CMD_PROVISION_INIT (0x01, Mode A)
    PROTO->>PROTO: Sinh Master_Seed (32B) & confirm_nonce (16B) bằng HW TRNG
    PROTO->>Owner: RESP_PROVISION_SEED (0x81): seed[32] || nonce[16] || device_id[4]

    Owner->>Owner: Dẫn xuất K_ENC, K_MAC, K_PIN bằng HKDF-SHA256
    Owner->>PROTO: CMD_PROVISION_CONFIRM (0x02, Mode B): magic 0x4F4B3031 (EtM)
    PROTO->>PROTO: Xác thực HMAC & Giải mã bằng confirm_nonce
    PROTO->>FSM: Callback on_provision_confirm()
    FSM->>HAL: Lưu Master_Seed + device_id vào NVS & Cập nhật sl_keyset_t
    PROTO->>Owner: RESP_OK (0x80, Mode B)
    FSM->>FSM: Chuyển trạng thái -> INPUT (StateFlag = 0x01)
```

---

## 4. Đặc Tả Chi Tiết Từng Trạng Thái

| Trạng thái                  | Hành động khi vào (`Entry`)                                                                                                                                                                                           | Hành động duy trì (`Do`)                                                                                                                                                                                                                                                                                                                       | Hành động khi thoát (`Exit`)                                                                                                                                                     | Hiển thị OLED / LED / Buzzer                                                                                                                                  |
| :---------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`BOOT_INIT`**       | Khởi tạo HAL (`sl_hal_init`), NVS (`storage->init`), đọc `Master_Seed`, `device_id`, `rtc_state`; chạy kiểm tra `RTC_TAMPER` 3 bước; khởi tạo `sl_pin_init`, `sl_ble_init`, `sl_ble_gatt_init`. | Đánh giá điều kiện khởi chạy (đã Provisioned chưa, còn Lockout không, nguyên nhân wakeup).                                                                                                                                                                                                                                            | Đồng bộ trạng thái sang `sl_ble_set_runtime_state()`.                                                                                                                           | LED khởi động ngắn; nếu `rtc_trusted == false` hiển thị ngay `RTC ERR - SYNC BLE`.                                                                   |
| **`SLEEP`**           | Tắt OLED (`sl_hal_oled_clear`), tắt toàn bộ LED/Buzzer, đảm bảo MOSFET động cơ (`GPIO 19`) ở mức `LOW` và `STBY` (`GPIO 27`) ở mức `LOW`, tắt quảng bá BLE.                                   | Gọi `sl_hal_enter_deep_sleep()` (cấu hình đánh thức `EXT0`/`EXT1` trên `GPIO 26` SDO của TTP229 và nút Setup `GPIO 36`).                                                                                                                                                                                                         | Khởi động lại luồng `BOOT_INIT` sau khi MCU thức dậy.                                                                                                                         | OLED tắt hoàn toàn, LED tắt, dòng tiêu thụ tối thiểu.                                                                                                  |
| **`INPUT`**           | Xóa `pin_buf`, đặt `pin_len = 0`, khởi động timer `input_timeout (10s)` và cửa sổ BLE Advertising `30s` (`StateFlag = 0x01`).                                                                            | - Poll `sl_hal_keypad_get_key()` non-blocking.- Nếu `'0'..'9'` và `pin_len < 9`: ghi vào `pin_buf`, reset timer `10s`, in thêm `*`.- Nếu `'*'`: xóa `pin_buf`, `pin_len = 0`.- Kiểm tra nút Setup giữ `>= 3s`, kiểm tra Reed Switch (`DOOR_FORCED_OPEN`), cập nhật `last_valid_utc` mỗi 1 giờ nếu thức dài. | Nếu chuyển sang `SLEEP`: dừng BLE Advertising.                                                                                                                                    | Dòng 0: `"ENTER PIN"` (hoặc `"RTC ERR - SYNC BLE"`).Dòng 1: Chuỗi dấu `"*****"` che PIN.Bíp ngắn (`50 ms`) mỗi phím chạm.                     |
| **`VERIFY`**          | Tạm dừng nhận phím mới; gọi kiểm tra `RTC_TAMPER` 3 bước trước khi xác thực.                                                                                                                                 | - Nếu `pin_len == 6`: gọi `sl_master_pin_verify()`.- Nếu `pin_len == 9`: gọi `sl_pin_verify()`.- Ngược lại: tính 1 lần sai.- Ghi bản ghi Audit Log tương ứng (`0x02`, `0x03`, `0x04`, `0x05`, `0x08`).                                                                                                                | **Bắt buộc** gọi `mbedtls_platform_zeroize(pin_buf, sizeof(pin_buf))` và đặt `pin_len = 0`.                                                                            | Dòng 0: `"VERIFYING..."`. Nếu sai: LED Đỏ sáng `500 ms` + 2 bíp ngắn + OLED hiển thị lý do (`"INVALID PIN"`, `"PIN EXPIRED"`, `"RTC ERR"`). |
| **`UNLOCK`**          | Gọi `sl_hal_lock_unlock()`; cập nhật `bolt_unlocked = true` và `sl_ble_set_runtime_state(1, ...)`; reset `failed_attempts = 0` và `lockout_stage = 0`.                                                       | - Liên tục đọc `sl_hal_door_is_closed()` (debounce `50 ms`).- Khi cửa đóng kín liên tục đủ `5.000 ms`, gọi `sl_hal_lock_lock()`.                                                                                                                                                                                                | Đặt `bolt_unlocked = false`, cập nhật `sl_ble_set_runtime_state(0, ...)`.                                                                                                      | Mở thành công: LED Xanh sáng + 1 bíp dài (`200 ms`) + OLED `"UNLOCKED"`. Khi chốt khóa lại: OLED `"LOCKED"`.                                     |
| **`LOCKOUT`**         | Ghi `lockout_until_utc = now_utc + (stage == 1 ? 60 : 300)`; ghi Log `0x05 (LOCKOUT_TRIGGERED)`; bật còi cảnh báo.                                                                                                  | - Bỏ qua mọi phím nhập trên TTP229 (chỉ nháy LED Đỏ + hiển thị thời gian đếm ngược).- Giữ cửa sổ BLE mở để chủ nhà có thể kết nối gỡ khóa bằng `CMD_UNLOCK`.- Giám sát `DOOR_FORCED_OPEN`.                                                                                                                      | Khi hết giờ hoặc được chủ nhà mở BLE: tắt còi/LED Đỏ.                                                                                                                     | OLED: `"LOCKED OUT"` + đếm ngược `XXs`. LED Đỏ nhấp nháy, còi bíp cảnh báo.                                                                     |
| **`SETUP_PROVISION`** | Gọi `sl_ble_gatt_clear_bonds()` (nếu reset từ nút Setup); đặt `setup_mode = true`; bật BLE Adv với `StateFlag = 0x00`; khởi động timeout `120s`.                                                         | Chờ kết nối BLE, hiển thị Passkey 6 số khi có callback `on_passkey_display`, xử lý `CMD_PROVISION_INIT (0x01)` và `CMD_PROVISION_CONFIRM (0x02)`.                                                                                                                                                                                    | Đặt `setup_mode = false`; nếu thất bại/timeout thì xóa `pending_seed` và `pending_confirm_nonce` qua `sl_ble_on_disconnect()`.                                         | OLED: `"SETUP MODE"` / `"PASSKEY: XXXXXX"`. LED Xanh + Đỏ nhấp nháy xen kẽ.                                                                            |
| **`BLE_SYNC`**        | Gọi `sl_ble_on_connect(ctx, mtu)`, cập nhật telemetry mới nhất (`sl_ble_set_runtime_state`), tạm khóa nhập PIN bàn phím để tránh tranh chấp tài nguyên.                                                 | Nhận gói từ `RX_CMD` -> `sl_ble_on_rx_chunk()` -> xử lý `CMD_HELLO (0x10)` và 6 lệnh Mode B qua callbacks (`UNLOCK`, `SYNC_TIME`, `GET_LOGS`, `CHANGE_MASTER_PIN`, `BLACKLIST_PIN`, `UNPAIR`). Kiểm tra timeout `Nonce (< 10s)`.                                                                                         | Gọi `sl_ble_on_disconnect(ctx)` (tự động xóa `session_nonce` và `rx_buf`). Nếu là `CMD_UNPAIR`: đợi `150-200 ms` sau `RESP_OK` rồi mới wipe NVS và xóa Bond. | OLED: `"BLE CONNECTED"` / `"SYNCING..."`. LED Xanh sáng ổn định.                                                                                        |

---

## 5. Bảng Chuyển Trạng Thái Đầy Đủ (State Transition Table)

| Trạng thái hiện tại                                      | Sự kiện (`Event`)                    | Điều kiện bảo vệ (`Guard`)                                                                                                                   | Hành động thực thi & API gọi                                                                                                                                         | Trạng thái đích                        |
| :----------------------------------------------------------- | :--------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :----------------------------------------- |
| `BOOT_INIT`                                                | `EVT_BOOT_DONE`                        | `!provisioned` hoặc nút Setup giữ `>= 3s`                                                                                                    | Bật `setup_mode = true`, xóa bond cũ nếu reset.                                                                                                                     | `SETUP_PROVISION`                        |
| `BOOT_INIT`                                                | `EVT_BOOT_DONE`                        | `provisioned && (now_utc < lockout_until_utc)`                                                                                                    | Khôi phục đếm ngược Lockout.                                                                                                                                        | `LOCKOUT`                                |
| `BOOT_INIT`                                                | `EVT_BOOT_DONE`                        | `provisioned` & wakeup do phím TTP229                                                                                                            | Bật BLE Adv `30s`, khởi tạo `pin_buf`.                                                                                                                             | `INPUT`                                  |
| `BOOT_INIT`                                                | `EVT_BOOT_DONE`                        | `provisioned` & không có phím/sự kiện                                                                                                        | Chuẩn bị ngủ sâu.                                                                                                                                                     | `SLEEP`                                  |
| `SLEEP`                                                    | `EVT_WAKE_KEYPAD` / `EVT_WAKE_SETUP` | Phần cứng đánh thức `EXT0`/`EXT1`                                                                                                          | Khởi chạy lại hệ thống HAL + NVS.                                                                                                                                    | `BOOT_INIT`                              |
| `INPUT`                                                    | `EVT_KEY_DIGIT`                        | `pin_len < 9`                                                                                                                                     | Lưu ký tự vào `pin_buf[pin_len++]`, reset timer `10s`, bíp ngắn, in `*`.                                                                                      | `INPUT`                                  |
| `INPUT`                                                    | `EVT_KEY_STAR`                         | Mọi trường hợp                                                                                                                                  | Xóa sạch `pin_buf`, `pin_len = 0`, reset timer `10s`.                                                                                                             | `INPUT`                                  |
| `INPUT`                                                    | `EVT_KEY_HASH`                         | `pin_len > 0`                                                                                                                                     | Chốt buffer nhập, chuyển xác thực.                                                                                                                                   | `VERIFY`                                 |
| `INPUT`                                                    | `EVT_SETUP_HOLD_3S`                    | Nút `GPIO 36` giữ liên tục `>= 3.000 ms`                                                                                                    | Xóa `pin_buf`, vào chế độ ghép nối lại.                                                                                                                         | `SETUP_PROVISION`                        |
| `INPUT`                                                    | `EVT_BLE_CONNECTED`                    | Liên kết `LE SC + ENC_MITM` hợp lệ                                                                                                            | Xóa `pin_buf`, `sl_ble_on_connect()`.                                                                                                                                | `BLE_SYNC`                               |
| `INPUT`                                                    | `EVT_IDLE_TIMEOUT`                     | Hết `10s` không phím **VÀ** hết cửa sổ BLE Adv `30s` **VÀ** `!bolt_unlocked`                                              | Xóa `pin_buf`, tắt OLED & BLE Adv.                                                                                                                                    | `SLEEP`                                  |
| `VERIFY`                                                   | `EVT_VERIFY_OK_MASTER`                 | `pin_len == 6` & `sl_master_pin_verify() == SL_OK`                                                                                              | Ghi Log `0x03`, reset Lockout, zeroize `pin_buf`.                                                                                                                     | `UNLOCK`                                 |
| `VERIFY`                                                   | `EVT_VERIFY_OK_OFFLINE`                | `pin_len == 9` & `sl_pin_verify() == SL_OK`                                                                                                     | Ghi Log `0x02` (`pin_short_id`), cập nhật `last_valid_utc`, zeroize `pin_buf`.                                                                                  | `UNLOCK`                                 |
| `VERIFY`                                                   | `EVT_VERIFY_FAIL`                      | Lỗi xác thực (`AUTH_FAIL` / `EXPIRED` / `BLACKLISTED` / `REPLAY` / `RTC_TAMPER` / sai độ dài) **VÀ** `failed_attempts < 5` | Ghi Log `0x04` (hoặc `0x08` nếu mới phát hiện tamper), báo lỗi OLED/LED/Buzzer, zeroize `pin_buf`.                                                           | `INPUT`                                  |
| `VERIFY`                                                   | `EVT_LOCKOUT_HIT`                      | `failed_attempts >= 5` hoặc `SL_ERR_LOCKED_OUT`                                                                                                | Tăng `lockout_stage` (`60s` -> `300s`), ghi Log `0x05`, zeroize `pin_buf`.                                                                                     | `LOCKOUT`                                |
| `UNLOCK`                                                   | `EVT_MOTOR_JAM`                        | `sl_hal_lock_unlock() != ESP_OK`                                                                                                                  | Ghi nhận lỗi cơ khí (`ERR_MOTOR_JAM`), phát 3 bíp dài, LED Đỏ.                                                                                                 | `INPUT`                                  |
| `UNLOCK`                                                   | `EVT_AUTO_RELOCK_DONE`                 | `sl_hal_door_is_closed() == true` liên tục `5s`                                                                                               | Gọi `sl_hal_lock_lock()`, cập nhật `lock_state = 0`. Nếu không còn BLE Adv -> `SLEEP`, ngược lại -> `INPUT`.                                             | `SLEEP` / `INPUT`                      |
| `UNLOCK`                                                   | `EVT_BLE_CONNECTED`                    | Owner App kết nối khi chốt đang mở                                                                                                             | Gọi `sl_ble_on_connect()`, giữ bộ đếm Auto-Relock chạy nền an toàn.                                                                                             | `BLE_SYNC`                               |
| `LOCKOUT`                                                  | `EVT_LOCKOUT_EXPIRED`                  | `now_utc >= lockout_until_utc` (hoặc hết bộ đếm monotonic nội bộ khi `RTC_TAMPER`)                                                       | Reset `failed_attempts = 0` (**giữ nguyên** `lockout_stage` để đợt sai kế tiếp lên `300s`).                                                          | `INPUT`                                  |
| `LOCKOUT`                                                  | `EVT_BLE_CONNECTED`                    | Owner App kết nối BLE hợp lệ                                                                                                                    | Cho phép chủ nhà vào `BLE_SYNC` (dùng `CMD_UNLOCK` sẽ gọi `sl_pin_reset_lockout()`).                                                                         | `BLE_SYNC`                               |
| `SETUP_PROVISION`                                          | `EVT_PROVISION_OK`                     | `CMD_PROVISION_CONFIRM (0x02)` hợp lệ & lưu NVS thành công                                                                                   | `on_provision_confirm()` lưu `Master_Seed`, dẫn xuất `sl_keyset_t`, cập nhật `sl_ble_update_keys()`, đặt `provisioned = true`.                           | `INPUT`                                  |
| `SETUP_PROVISION`                                          | `EVT_SETUP_TIMEOUT`                    | Quá `120s` không hoàn tất ghép nối                                                                                                          | Hủy phiên, xóa `pending_seed`, tắt BLE Adv.                                                                                                                         | `SLEEP`                                  |
| `BLE_SYNC`                                                 | `EVT_BLE_CMD_UNLOCK`                   | `CMD_UNLOCK (0x20)` qua EtM hợp lệ                                                                                                              | Gọi `sl_pin_reset_lockout()`, ghi Log `0x01` (`batt_mv`), gửi `RESP_OK`, mở chốt.                                                                             | `UNLOCK`                                 |
| `BLE_SYNC`                                                 | `EVT_BLE_CMD_MGMT`                     | `SYNC_TIME (0x21)`, `GET_LOGS (0x22)`, `CHANGE_MASTER_PIN (0x23)`, `BLACKLIST_PIN (0x24)` hợp lệ                                          | Thực thi callback tương ứng (`sl_hal_rtc_set_utc`, `log_get_page`, `save_master_pin_hash`, `sl_pin_revoke` + Log `0x07`), gửi `RESP_OK` / `RESP_LOGS`. | `BLE_SYNC`                               |
| `BLE_SYNC`                                                 | `EVT_BLE_CMD_UNPAIR`                   | `CMD_UNPAIR (0x30)` đúng magic `0x554E5052`                                                                                                   | Gửi `RESP_OK` -> chờ `150-200 ms` -> ngắt kết nối -> `wipe_all_credentials()` + `sl_ble_gatt_clear_bonds()` + zeroize keys.                                  | `SETUP_PROVISION`                        |
| `BLE_SYNC`                                                 | `EVT_BLE_RATE_LIMIT`                   | `auth_fail_count >= 3` (lỗi HMAC / Replay / Frame)                                                                                               | Gửi `RESP_ERR (0x08)`, ghi Log `0x06 (BLE_REPLAY_REJECTED)` nếu là replay, chủ động ngắt kết nối BLE.                                                        | `INPUT`                                  |
| `BLE_SYNC`                                                 | `EVT_BLE_DISCONNECTED`                 | Chủ nhà ngắt kết nối hoặc rớt sóng                                                                                                          | `sl_ble_on_disconnect()` (xóa Nonce & RX buffer). Quay về `LOCKOUT` nếu vẫn đang trong thời gian khóa, ngược lại về `INPUT`.                             | `INPUT` / `LOCKOUT`                    |
| **Mọi trạng thái** (khi `bolt_unlocked == false`) | `EVT_DOOR_FORCED`                      | `sl_hal_door_is_closed()` chuyển `true -> false` khi chốt đang khóa                                                                         | Ghi Log `0x09 (DOOR_FORCED_OPEN)`, hú còi báo động + nháy LED Đỏ (không mở khóa).                                                                            | *(Giữ nguyên trạng thái hiện tại)* |
| **Bất kỳ (Lỗi nội bộ)**                           | `default:`                             | Trạng thái không hợp lệ (Memory corruption)                                                                                                    | Zeroize buffer PIN, cắt nguồn động cơ, đặt trạng thái an toàn `SL_STATE_SLEEP`.                                                                               | `SLEEP`                                  |

---

## 6. Cơ Chế Tích Hợp Phòng Thủ `RTC_TAMPER` 3 Bước Trong FSM (`FR-14`)

Hàm kiểm tra `lock_fsm_check_rtc_integrity()` được gọi tại **3 thời điểm bắt buộc**: (1) trong `BOOT_INIT`, (2) ngay đầu trạng thái `VERIFY`, và (3) định kỳ mỗi `3.600 giây` khi MCU thức lâu.

1. **Bước 1 — Phát hiện bất thường:**
   * Gọi `sl_hal_rtc_get_utc(&now_utc)`:
     * Trả về `ESP_FAIL` (lỗi I2C NACK/timeout) $\rightarrow$ **TAMPER**.
     * Trả về `ESP_ERR_INVALID_STATE` (`OSF == 1` tại bit 7 thanh ghi `0x0F` DS3231) $\rightarrow$ **TAMPER**.
   * Đọc `(last_valid_utc, rtc_trusted)` từ NVS (`storage->load_rtc_state`):
     * Nếu `now_utc < SL_RTC_MIN_VALID_UTC` (`1767225600U` — `2026-01-01T00:00:00Z`) $\rightarrow$ **TAMPER**.
     * Nếu `now_utc < last_valid_utc` (đồng hồ bị tua ngược) $\rightarrow$ **TAMPER**.
     * Nếu `(last_valid_utc > 0U) && (now_utc > last_valid_utc) && ((now_utc - last_valid_utc) > SL_RTC_MAX_FUTURE_JUMP_SEC)` (nhảy cóc quá `365 ngày` theo `sl_types.h`) $\rightarrow$ **TAMPER**.
2. **Bước 2 — Phản ứng Fail-Closed bền vững:**
   * Nếu vừa chuyển từ `rtc_trusted == true` sang `false`: lưu `save_rtc_state(last_valid_utc, false)` vào NVS, ghi bản ghi `SL_LOG_EVT_RTC_TAMPER (0x08)`, hiển thị `sl_hal_oled_show_rtc_error()` (`"RTC ERR - SYNC BLE"`).
   * Truyền `rtc_trusted = false` vào `sl_pin_verify()`: khóa tuyệt đối mã `Duration`, mã `One-time` và toàn bộ Pha 2 (24h); **vẫn cho phép** mã `Permanent` đã kích hoạt trong Whitelist `W`, Master PIN 6 số (`sl_master_pin_verify`), Owner BLE (`CMD_UNLOCK`) và chìa cơ.
   * **Lưu ý đặc biệt cho bộ đếm Lockout khi `RTC_TAMPER`:** Trong trạng thái `LOCKOUT`, khi `rtc_trusted == false`, thời gian đếm ngược `60s` / `300s` phải sử dụng bộ đếm đơn điệu nội bộ của ESP32 (`esp_timer_get_time()`), không phụ thuộc đồng hồ DS3231 đang bị lỗi.
3. **Bước 3 — Phục hồi có xác thực duy nhất:**
   * Chỉ khi nhận lệnh `CMD_SYNC_TIME (0x21)` hợp lệ qua kênh BLE đã Bonding + EtM: callback `on_sync_time(new_utc)` gọi `sl_hal_rtc_set_utc(new_utc)` (xóa `OSF = 0`), lưu `save_rtc_state(new_utc, true)`, cập nhật `sl_ble_set_runtime_state(..., rtc_trusted = true, ...)` và xóa cảnh báo trên OLED.

---

## 7. Bảng Ánh Xạ Sự Kiện FSM Sang Audit Log (`20 Bytes` Hash-Chained)

Mọi sự kiện an ninh quan trọng phát sinh từ FSM đều đi qua `sl_audit_log_append(storage, timestamp_utc, event_type, result_code, pin_short_id)`:

| Mã `sl_log_event_t` | Tên sự kiện                     | Trạng thái FSM phát sinh             | `result_code`                                                       | Nội dung `pin_short_id[4B]`                                 |
| :--------------------: | :--------------------------------- | :-------------------------------------- | :-------------------------------------------------------------------- | :------------------------------------------------------------- |
|        `0x01`        | `SL_LOG_EVT_BLE_UNLOCK`          | `BLE_SYNC -> UNLOCK`                  | `0x00`                                                              | `batt_mv (uint16_LE) \|\| 0x0000`                              |
|        `0x02`        | `SL_LOG_EVT_PIN_UNLOCK`          | `VERIFY -> UNLOCK`                    | `0x00`                                                              | `PinHash_8B[0..3]` của mã 9 số                            |
|        `0x03`        | `SL_LOG_EVT_MASTER_PIN_UNLOCK`   | `VERIFY -> UNLOCK`                    | `0x00`                                                              | `0x00000000` (Master PIN 6 số)                              |
|        `0x04`        | `SL_LOG_EVT_PIN_FAIL`            | `VERIFY -> INPUT/LOCKOUT`             | Mã lỗi (`AUTH_FAIL`, `EXPIRED`, `BLACKLISTED`, `REPLAY`...) | `PinHash_8B[0..3]` (nếu là mã 9 số) hoặc `0x00000000` |
|        `0x05`        | `SL_LOG_EVT_LOCKOUT_TRIGGERED`   | `VERIFY -> LOCKOUT`                   | `lockout_stage` (`0x01` = 60s, `0x02` = 300s)                   | `0x00000000`                                                 |
|        `0x06`        | `SL_LOG_EVT_BLE_REPLAY_REJECTED` | `BLE_SYNC`                            | `SL_BLE_ERR_NONCE_INVALID` / `SL_BLE_ERR_HMAC_FAILED`             | `batt_mv (uint16_LE) \|\| 0x0000`                              |
|        `0x07`        | `SL_LOG_EVT_PIN_REVOKED`         | `BLE_SYNC` (`CMD_BLACKLIST_PIN`)    | `0x00`                                                              | `pin_hash[0..3]` của mã bị thu hồi                       |
|        `0x08`        | `SL_LOG_EVT_RTC_TAMPER`          | `BOOT_INIT` / `VERIFY`              | Mã nguyên nhân (`I2C`, `OSF`, `ROLLBACK`, `JUMP`)          | `0x00000000`                                                 |
|        `0x09`        | `SL_LOG_EVT_DOOR_FORCED_OPEN`    | Mọi trạng thái khi chốt đang khóa | `0x01`                                                              | `batt_mv (uint16_LE) \|\| 0x0000`                              |

---

## 8. Đặc Tả Cấu Trúc Dữ Liệu & Quy Chuẩn MISRA-C Cho Triển Khai `lock_fsm`

Thiết kế FSM tuân thủ đầy đủ `rule.md` (MISRA-C:2004 Subset) và `docs/misra_deviations.md`:

* **Rule 20.4 & 16.2:** Toàn bộ ngữ cảnh FSM (`sl_fsm_ctx_t`) cấp phát tĩnh ở vùng `static` của module điều khiển, tuyệt đối không dùng `malloc`/`free`, không đệ quy.
* **Rule 6.3, 10.6, 12.7:** Chỉ sử dụng `uint8_t`, `uint16_t`, `uint32_t`, `uint64_t`, `bool`; mọi hằng số unsigned đều có hậu tố `U` (`5000U`, `10000U`, `30000U`, `120000U`); không thực hiện phép toán bitwise trên số có dấu.
* **Rule 14.8, 14.9, 14.10, 15.2, 15.3:** Mọi `if`/`else`/`for`/`while` đều bọc `{ }`; mọi `switch (ctx->state)` và `switch (event)` đều có `break;` ở từng nhánh và nhánh `default:` fail-safe.
* **Bảo mật Security Level `RED`:** Mọi buffer chứa PIN thô (`pin_buf[SL_PIN_DIGITS_LEN]`) chỉ tồn tại tạm thời trong RAM tĩnh của FSM và phải được xóa ngay bằng `mbedtls_platform_zeroize()` tại một điểm thoát duy nhất sau khi xác thực hoặc khi hủy nhập.

### Giao Diện Cấu Trúc Tham Chiếu (`sl_lock_fsm.h` — Bản thiết kế)

```c
#ifndef SL_LOCK_FSM_H
#define SL_LOCK_FSM_H

#include <stdbool.h>
#include <stdint.h>
#include "sl_ble_proto.h"
#include "sl_offline_pin.h"
#include "sl_storage.h"
#include "sl_types.h"

/** @brief Các hằng số thời gian chốt cứng cho FSM (đơn vị mili-giây). */
#define SL_FSM_INPUT_TIMEOUT_MS      10000U  /**< 10s không thao tác phím -> hủy nhập. */
#define SL_FSM_AUTO_RELOCK_MS         5000U  /**< 5s sau khi cửa đóng kín -> tự khóa. */
#define SL_FSM_BLE_ADV_WINDOW_MS     30000U  /**< 30s cửa sổ quảng bá BLE sau wakeup. */
#define SL_FSM_SETUP_HOLD_MS          3000U  /**< 3s nhấn giữ nút Setup mặt trong. */
#define SL_FSM_SETUP_TIMEOUT_MS     120000U  /**< 120s chờ ghép nối ở SETUP_PROVISION. */
#define SL_FSM_UNPAIR_DELAY_MS         200U  /**< 200ms chờ Notify RESP_OK trước khi wipe. */
#define SL_FSM_RTC_WATERMARK_MS    3600000U  /**< 1 giờ cập nhật last_valid_utc một lần. */

/** @brief 7 trạng thái chốt cứng theo SPEC.md §6. */
typedef enum {
    SL_STATE_SLEEP           = 0U,
    SL_STATE_INPUT           = 1U,
    SL_STATE_VERIFY          = 2U,
    SL_STATE_UNLOCK          = 3U,
    SL_STATE_LOCKOUT         = 4U,
    SL_STATE_SETUP_PROVISION = 5U,
    SL_STATE_BLE_SYNC        = 6U
} sl_fsm_state_t;

/** @brief Ngữ cảnh cấp phát tĩnh của Core FSM. */
typedef struct {
    sl_fsm_state_t         state;
    sl_keyset_t            keys;
    sl_pin_ctx_t           pin_ctx;
    sl_ble_ctx_t           ble_ctx;
    const sl_storage_if_t *storage;
    uint32_t               device_id;
    bool                   provisioned;
    bool                   rtc_trusted;
    bool                   bolt_unlocked;
    bool                   ble_connected;
    char                   pin_buf[SL_PIN_DIGITS_LEN];
    uint8_t                pin_len;
    uint64_t               state_enter_ms;
    uint64_t               last_key_ms;
    uint64_t               door_closed_since_ms;
    uint64_t               lockout_expire_mono_ms;
    uint64_t               last_watermark_ms;
} sl_fsm_ctx_t;

sl_status_t    sl_fsm_init(sl_fsm_ctx_t *ctx, const sl_storage_if_t *storage);
void           sl_fsm_step(sl_fsm_ctx_t *ctx, uint64_t now_mono_ms);
sl_fsm_state_t sl_fsm_get_state(const sl_fsm_ctx_t *ctx);

#endif /* SL_LOCK_FSM_H */
```
