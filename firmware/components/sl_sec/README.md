# `sl_sec` — SmartLock Security, BLE v1.0 & Offline Time-PIN Component (`v1.0.0`)

Component bảo mật lõi phía ESP32 của hệ thống **Khóa Cửa Thông Minh Ngoại Tuyến (`Smart_Lock` — SPEC v1.0)**, phụ trách toàn bộ mật mã ứng dụng, giao thức BLE v1.0 (GATT + Framing + Encrypt-then-MAC), xác thực Offline Time-PIN / Master PIN, kiểm soát toàn vẹn RTC DS3231, lưu trữ bền vững NVS và nhật ký Audit Log nối chuỗi băm 20 byte.

- **Phiên bản:** `1.0.0` (`sl_sec_get_version()` = `0x010000U`)
- **Nền tảng mục tiêu:** ESP32-WROOM-32 (**ESP-IDF v5.5.6**, NimBLE, HW-accelerated `mbedTLS`, `nvs_flash`) & **Host PC** (`gcc -std=c11` + `Unity` + `ASan/UBSan`)
- **Chuẩn mã nguồn:** ISO C11, cấp phát tĩnh 100% (không `malloc`/`free`, không đệ quy), **MISRA-C:2012** (ngoại lệ chuẩn hóa trong [docs/misra_deviations.md](../../../docs/misra_deviations.md))

---

## 1. Kiến trúc Phân tầng & Danh mục File

Thiết kế tuân thủ nguyên tắc **Dependency Inversion (Đảo ngược phụ thuộc)** và **Separation of Concerns**: toàn bộ nghiệp vụ mật mã, giao thức BLE và logic PIN viết bằng C11 thuần, hoàn toàn độc lập phần cứng, giao tiếp với tầng ngoài thông qua bảng con trỏ hàm (`sl_storage_if_t`, `sl_ble_callbacks_t`).

```text
                       Mobile Host App (Flutter / Dart)
                                      │
                BLE 4.2 Radio (LE SC + Passkey + AES-128-CCM + GATT)
                                      │
┌─────────────────────────────────────▼─────────────────────────────────────┐
│  sl_ble_gatt.c   [ESP32-only — NimBLE GAP / SMP / GATT / esp_timer]       │
│   • Quảng bá SETUP_ADV (120s) / NORMAL_ADV (30s), Max Bonds = 1           │
│   • Cưỡng chế ENC_MITM trên GATT, sinh Passkey 6 số TRNG -> OLED callback │
│   • Idle disconnect 15s, Unpair deferred disconnect 200ms, 20ms pacing    │
└──────────┬──────────────────────────────────────────────────▲─────────────┘
           │ on_connect / on_mtu_changed /                    │ send_notify()
           │ on_rx_chunk / on_disconnect                      │
┌──────────▼──────────────────────────────────────────────────┴─────────────┐
│  sl_ble_proto.c  [Portable C11 — Host & ESP32]                            │
│   • Fallback Chunking 2B (MTU < 185) <-> Mode A / Mode B Frame Parser     │
│   • Single-use Nonce 16B, EtM Verify, Dispatch 9 Opcodes, Audit Log 20B   │
└──────────┬──────────────────────────┬───────────────────────┬─────────────┘
           │                          │                       │
           ▼                          ▼                       ▼
   sl_offline_pin.c             sl_crypto.c              sl_storage.h
 [Portable C11]               [Portable C11 +         (sl_storage_if_t vtable)
  • Feistel 30b + CW            mbedTLS / TRNG]               │
  • Pha 1 (B->U->W)           • HKDF-SHA256           ┌───────┴────────┐
  • Pha 2 (24h, d<d)          • AES-128-CBC + EtM     ▼                ▼
  • Master PIN PBKDF2         • PBKDF2 (10k)     sl_storage_nvs.c  sl_storage_mock.c
  • RTC_TAMPER & Lockout      • CT Compare       [ESP32 NVS]       [Host RAM Mock]
           │                          ▲
           └──────── sl_ble_callbacks_t ────────► sl_core / main.c
                    (Servo, DS3231, OLED, FSM)
```

### Danh mục mã nguồn trong `firmware/components/sl_sec/`

| File | Môi trường build | Vai trò chính |
| :--- | :---: | :--- |
| [include/sl_types.h](include/sl_types.h) | Host + ESP32 | Hằng số giao thức đóng băng, mã lỗi `sl_status_t`, `sl_cmd_id_t`, `sl_resp_id_t`, `sl_ble_err_t`, `sl_log_event_t`, `sl_keyset_t`, `sl_audit_log_record_t`. |
| [include/sl_crypto.h](include/sl_crypto.h) / [src/sl_crypto.c](src/sl_crypto.c) | Host + ESP32 | HKDF-SHA256, TRNG/CSPRNG, HMAC-SHA256, EtM (`AES-128-CBC` PKCS#7 + `HMAC-SHA256`), PBKDF2-HMAC-SHA256 (`10,000` vòng), so sánh hằng thời gian & zeroize stack. |
| [include/sl_storage.h](include/sl_storage.h) / [src/sl_storage_nvs.c](src/sl_storage_nvs.c) | `.h`: cả 2; `.c`: ESP32-only | Giao diện trừu tượng `sl_storage_if_t` và backend NVS Flash trên 3 namespace (`"sl_sec"`, `"sl_pin"`, `"sl_log"`); hỗ trợ chuyển đổi `CONFIG_SL_NVS_ENCRYPTION`. |
| [include/sl_offline_pin.h](include/sl_offline_pin.h) / [src/sl_offline_pin.c](src/sl_offline_pin.c) | Host + ESP32 | Offline Time-PIN Feistel 30-bit (`6` vòng, Cycle-Walking), máy trạng thái 2 pha, kiểm tra `RTC_TAMPER`, lockout lũy tiến (`60s -> 300s`), Master PIN PBKDF2. |
| [include/sl_ble_proto.h](include/sl_ble_proto.h) / [src/sl_ble_proto.c](src/sl_ble_proto.c) | Host + ESP32 | Đóng/mở khung BLE v1.0, Fallback Chunking 2-byte, Nonce 16B dùng 1 lần, 9 Opcode (`0x01..0x30`), rate-limit 3 lỗi, `sl_audit_log_append()`. |
| [include/sl_ble_gatt.h](include/sl_ble_gatt.h) / [src/sl_ble_gatt.c](src/sl_ble_gatt.c) | ESP32-only | Wrapper NimBLE GAP/SMP (`LE SC + MITM + DISP_ONLY`, `Max Bonds = 1`) và GATT Server (`SmartLock Control Service`, `RX_CMD`, `TX_RESP`). |
| [CMakeLists.txt](CMakeLists.txt) | ESP32 | Khai báo `SRCS`, `INCLUDE_DIRS "include"`, `REQUIRES mbedtls nvs_flash bt esp_hw_support esp_common esp_timer`. |

---

## 2. Mật mã học, Hệ thống Khóa & Quy ước Endianness

### 2.1. Quy ước Thứ tự Byte (Endianness Contract — Zero Drift)
- **Little-Endian (`LE`):** Toàn bộ `Header`, `Payload`, trường số nguyên trên khung nhị phân BLE (`device_id`, `epoch_utc`, `batt_mv`, `start_idx`, `total_logs`, `expire_hour_utc`) và bản ghi Audit Log `20B`.
- **Big-Endian (`BE`):** Toàn bộ chuỗi đầu vào cho hàm băm/MAC/KDF: `HKDF salt = uint32_BE(device_id)`, `PIN_TWEAK` (`BE32(device_id) || BE32(T)`), `AUTH` (`BE16(d)`), hàm vòng `F` (`BE16(half)`), và `PinHash_8B` (`BE32(C)`).

### 2.2. Phân cấp Khóa & Quản lý Vòng đời

```text
  HW TRNG (esp_fill_random)
            │
            ▼
     Master_Seed (32B)  ──────────► Lưu NVS ("sl_sec"/"seed") chỉ sau 0x02 CONFIRM
            │                       [Release: mã hóa bởi NVS Keys 4KB @ 0xF000 + eFuse]
            │
            ▼  HKDF-SHA256(IKM = Master_Seed, Salt = uint32_BE(device_id))
     ┌──────┼───────────────────────┐
     ▼      ▼                       ▼
  k_enc    k_mac                  k_pin   (Chỉ tồn tại trên RAM; zeroize khi UNPAIR)
  (16B)    (32B)                  (32B)
  "BLE_ENC_V1"  "BLE_MAC_V1"      "PIN_FEISTEL_V1"
     │      │                       │
     ▼      ▼                       ├──► PinHash_8B = SHA-256(k_pin || BE32(C))[0..7]
  BLE EtM (AES-128-CBC + HMAC)      └──► K_T (32B, ephemeral trên stack mỗi giờ T)
```

| Khóa / Bí mật | Độ dài | Cách sinh / Nơi lưu | Thời điểm xóa |
| :--- | :---: | :--- | :--- |
| `Master_Seed` | `32B` | HW TRNG lúc Provisioning / Lưu NVS | `CMD_UNPAIR` hoặc Factory Reset |
| `k_enc`, `k_mac`, `k_pin` | `16B`, `32B`, `32B` | `HKDF-SHA256` từ `Master_Seed` / Chỉ giữ trên RAM | `sl_ble_deinit()`, `CMD_UNPAIR`, reboot |
| `K_T` (`PIN_TWEAK`), `PRK` | `32B` | Tính tức thời trên stack trong Pha 2 / HKDF | `mbedtls_platform_zeroize()` trước khi return |
| `LTK`, `IRK` *(Link Layer)* | `16B`, `16B` | NimBLE LE Secure Connections / NVS NimBLE (`CONFIG_BT_NIMBLE_NVS_PERSIST=y`) | `sl_ble_gatt_clear_bonds()` / `disconnect_and_clear_bonds()` |
| Master PIN Hash | `16B` salt + `32B` digest | `PBKDF2-HMAC-SHA256` (`10,000` vòng) / Lưu NVS | Ghi đè khi `0x23` hoặc xóa khi `wipe_all_credentials()` |

### 2.3. Thông số Đầu vào / Đầu ra các Thuật toán Mật mã

| Thuật toán | Hàm cài đặt | Đầu vào (Input) | Đầu ra (Output) |
| :--- | :--- | :--- | :--- |
| **HKDF-SHA256** | `sl_crypto_derive_keys()` | `master_seed[32B]`, `salt = BE32(device_id)[4B]`, `info` (`"BLE_ENC_V1"` `10B`, `"BLE_MAC_V1"` `10B`, `"PIN_FEISTEL_V1"` `14B`) | `k_enc[16B]`, `k_mac[32B]`, `k_pin[32B]` (`PRK` `32B` bị xóa ngay) |
| **AES-128-CBC + PKCS#7** | `sl_crypto_etm_encrypt/decrypt()` | `k_enc[16B]`, `IV[16B]` (TRNG mỗi gói), `plaintext[3..126B]` | `ciphertext` bội số `16B` (`16B` lệnh thường; `16..128B` log page) |
| **HMAC-SHA256** | `sl_crypto_hmac_sha256()` | BLE EtM: `k_mac[32B]`, `Header[4] \|\| Nonce[16] \|\| IV[16] \|\| CT`<br>PIN Tweak/Auth/F: `k_pin` hoặc `K_T` (`32B`) | BLE Tag cắt `16B` đầu; `K_T` `32B`; `AuthTag` `17 bit`; Round `F` `15 bit` |
| **30-bit Feistel (6 vòng)** | `feistel_30bit_decrypt_block()` | `K_T[32B]`, khối `30 bit` (`15b + 15b`, `0..999,999,999`) | Khối `30 bit` (`[29]=0 \| [28..19]=d \| [18..17]=type \| [16..0]=AuthTag`) |
| **SHA-256** | `mbedtls_sha256()` | `PinHash_8B`: `k_pin[32B] \|\| BE32(C)[4B]` (`36B`)<br>Audit Log: `prev_chain[8B] \|\| body[12B]` (`20B`) | `PinHash_8B` cắt `8B` đầu (`pin_short_id = [0..3]`); `chain_hash` cắt `8B` đầu |
| **PBKDF2-HMAC-SHA256** | `sl_crypto_pbkdf2_sha256()` | `password[6B]` ASCII, `salt[16B]`, `iterations = 10000U` | `master_pin_hash[32B]` |
| **Constant-Time Compare** | `sl_crypto_ct_equal()` | `a`, `b`, `len` | `bool` (XOR tích lũy qua `volatile uint8_t diff`, không thoát sớm) |

---

## 3. Giao thức BLE v1.0 & NimBLE GATT Server

### 3.1. GAP Advertising & Connection Parameters ([sl_ble_gatt.c](src/sl_ble_gatt.c))
- **Advertising (`ADV_IND`, `26B <= 31B`):** Flags `0x06` (`3B`) + Complete 128-bit Service UUID (`18B`) + Manufacturer Specific Data `0xFFFF || mode_flag` (`5B`).
- **Scan Response (`SCAN_RSP`):** Complete Local Name (mặc định `"SLOCK-0000"` hoặc tên `cfg->device_name` do `sl_core` cấp).
- **2 chế độ quảng bá:**
  - `SL_BLE_ADV_MODE_SETUP` (`0x00`): thời lượng `120s`, chu kỳ `100 ms`, mở LE Secure Connections Pairing + OLED Passkey 6 số ngẫu nhiên (`[0..999999]`, rejection sampling trần `4294000000U` chống modulo bias), cho phép `BLE_GAP_REPEAT_PAIRING_RETRY`.
  - `SL_BLE_ADV_MODE_NORMAL` (`0x01`): thời lượng `30s`, chu kỳ `50 ms`, từ chối mọi yêu cầu pairing mới (`BLE_GAP_EVENT_PASSKEY_ACTION` tự ngắt kết nối; `BLE_GAP_REPEAT_PAIRING_IGNORE`).
- **Connection Parameters & Timers:**
  - Preferred MTU: `247B` (`SL_GATT_PREFERRED_MTU`); ngưỡng không phân mảnh: `185B` (`SL_GATT_NO_CHUNK_MTU`, ATT payload `182B`).
  - Connection Interval: `15 ms – 30 ms` (`12..24 × 1.25 ms`), Slave Latency: `0`, Supervision Timeout: `4000 ms` (`400 × 10 ms`).
  - Idle Timeout: `15s` (`esp_timer` ngắt link khi không có tương tác).
  - Deferred Disconnect: `200 ms` sau khi xếp hàng Notify cho `CMD_UNPAIR` (kèm `ble_store_clear()`) hoặc đạt `auth_fail_count >= 3`.

### 3.2. GATT Database & Quyền truy cập (ATT Permissions)

| Thành phần | UUID | Cấp bậc | Properties | ATT Permissions (`min_key_size = 16`) |
| :--- | :--- | :--- | :--- | :--- |
| **SmartLock Control Service** | `7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F` | Primary Service | — | Mở khi Discover Services |
| **`RX_CMD`** | `7A100002-4E2B-4C8F-9A3D-8F1C2B3D4E5F` | Characteristic | `Write` (có ATT Response) | `BLE_GATT_CHR_F_WRITE_ENC \| BLE_GATT_CHR_F_WRITE_AUTHEN` (+ kiểm tra kép `encrypted && authenticated` trong `sl_gatt_chr_access`) |
| **`TX_RESP`** | `7A100003-4E2B-4C8F-9A3D-8F1C2B3D4E5F` | Characteristic | `Notify` (cấm Read/Write) | `BLE_GATT_CHR_F_NOTIFY_INDICATE_ENC \| BLE_GATT_CHR_F_NOTIFY_INDICATE_AUTHEN` |
| **CCCD** | `0x2902` | Descriptor (dưới `TX_RESP`) | `Read / Write` | Tự động gắn `BLE_ATT_F_WRITE_ENC \| BLE_ATT_F_WRITE_AUTHEN` từ `TX_RESP` |

### 3.3. Khung gói tin Nhị phân Mode A / Mode B & Fallback Chunking ([sl_ble_proto.c](src/sl_ble_proto.c))

- **Header chung `4B` (Offset `0..3`):** `[Version (0x01) | Opcode (1B) | Flags (1B) | PayloadLen (1B)]`
  - `Flags` bitmask (`SL_BLE_FLAG_VALID_MASK = 0x07U`):
    - Bit 0 (`0x01`): `SL_BLE_FLAG_ENCRYPTED` (`0` = Mode A, `1` = Mode B Encrypt-then-MAC).
    - Bit 1 (`0x02`): `SL_BLE_FLAG_IS_RESPONSE` (`0` = App → Lock, `1` = Lock → App, chống Reflection).
    - Bit 2 (`0x04`): `SL_BLE_FLAG_HAS_MORE` (`1` = còn trang Audit Log tiếp theo).
- **Mode A (`Flags.ENCRYPTED = 0`):** `[Header: 4B] || [Plaintext: PayloadLen B]` — chỉ chấp nhận `0x01`, `0x81`, `0x10`, `0x90`, `0xFF`. Mọi lệnh nghiệp vụ gửi với `ENCRYPTED = 0` bị từ chối ngay (`SL_BLE_ERR_INVALID_FRAME`) chống hạ cấp (Downgrade Attack).
- **Mode B (`Flags.ENCRYPTED = 1`):** `[Header: 4B] || [IV: 16B] || [Ciphertext: N*16B] || [HMAC_Tag: 16B]` (overhead `36B`, max buffer tĩnh `SL_BLE_MAX_FRAME_SIZE = 256U`):
  - `HMAC_Tag = HMAC-SHA256(k_mac, Header[4B] || Nonce[16B] || IV[16B] || Ciphertext)[0..15]`.
  - Thứ tự kiểm tra: kiểm tra chiều dài & cờ → kiểm tra `provisioned` & `nonce_valid` → sao chép `session_nonce` sang `local_nonce` và **xóa ngay bản gốc trên `ctx`** → xác thực `HMAC_Tag` hằng thời gian **trước** khi giải mã AES-CBC & kiểm tra PKCS#7 → dispatch Opcode → dùng `local_nonce` ký `RESP_OK`/`RESP_LOGS_PAGE` → zeroize `local_nonce`.
- **2-Byte Fallback Chunking (`negotiated_mtu < 185U`):** Khi gói dài hơn `mtu - 3`, tự tách thành tối đa 10 mảnh (`MTU = 23B` → mỗi lát tối đa `18B`, tổng gói log `164B <= 10` mảnh) gắn subheader `[ChunkIdx (0..N-1) | TotalChunks (N)]` ở đầu. `sl_ble_gatt_send_notify()` chèn `vTaskDelay(20 ms)` giữa các mảnh.

### 3.4. Bảng 14 Opcodes & 8 Mã lỗi Giao thức

| Opcode | Tên gói | Mode | Chiều | Cấu trúc Payload gốc (Little-Endian) |
| :---: | :--- | :---: | :---: | :--- |
| `0x01` | `SL_CMD_PROVISION_INIT` | A | App → Lock | Rỗng (`0B`), chỉ hợp lệ khi `setup_mode == true && !provisioned` |
| `0x81` | `SL_RESP_PROVISION_SEED` | A | Lock → App | `pending_seed[32B] \|\| confirm_nonce[16B] \|\| device_id[4B]` (`52B`) |
| `0x02` | `SL_CMD_PROVISION_CONFIRM` | B | App → Lock | `confirm_magic` (`0x4F4B3031U`, `4B`), dùng `confirm_nonce` |
| `0x10` | `SL_CMD_HELLO` | A | App → Lock | Rỗng (`0B`) |
| `0x90` | `SL_RESP_NONCE` | A | Lock → App | `nonce[16B] \|\| lock_state[1B] \|\| rtc_trusted[1B] \|\| anchor_chain_hash[8B]` (`26B`) |
| `0x20` | `SL_CMD_UNLOCK` | B | App → Lock | `action (0x01)[1B] \|\| reserved[3B]` (`4B`) |
| `0x21` | `SL_CMD_SYNC_TIME` | B | App → Lock | `epoch_utc (uint32 >= 1767225600)[4B] \|\| tz_offset_min (int16 in [-720, 840])[2B]` (`6B`) |
| `0x22` | `SL_CMD_GET_LOGS` | B | App → Lock | `start_idx (uint16)[2B] \|\| max_count (1..6, cap=6)[1B]` (`3B`) |
| `0xA2` | `SL_RESP_LOGS_PAGE` | B | Lock → App | `total_logs[2B] \|\| start_idx[2B] \|\| count[1B] \|\| reserved[1B] \|\| records[count*20B]` (tối đa `126B` → khung `164B`) |
| `0x23` | `SL_CMD_CHANGE_MASTER_PIN` | B | App → Lock | `pin_len (=6)[1B] \|\| pin_ascii[6B]` (`7B`) |
| `0x24` | `SL_CMD_BLACKLIST_PIN` | B | App → Lock | `pin_hash[8B] \|\| expire_hour_utc[4B]` (`12B`) |
| `0x30` | `SL_CMD_UNPAIR` | B | App → Lock | `magic` (`0x554E5052U` `"UNPR"`, `4B`); gửi `RESP_OK` **trước** khi xóa khóa & gọi `on_unpair()` |
| `0x80` | `SL_RESP_OK` | B | Lock → App | `ref_opcode[1B] \|\| lock_state[1B] \|\| batt_mv[2B] \|\| epoch_utc[4B]` (`8B`) |
| `0xFF` | `SL_RESP_ERR` | A | Lock → App | `ref_opcode[1B] \|\| err_code[1B]` (`2B`) |

- **Mã lỗi `sl_ble_err_t`:** `0x01 INVALID_FRAME`, `0x02 NONCE_INVALID` (kèm ghi log `0x06`), `0x03 HMAC_FAILED`, `0x04 DECRYPT_FAILED`, `0x05 INVALID_STATE`, `0x06 STORAGE_FAIL`, `0x07 MOTOR_JAM`, `0x08 RATE_LIMITED` (`>= 3` lỗi auth liên tiếp trong phiên → cắt kết nối sau `200 ms`).

---

## 4. Offline Time-PIN, Master PIN & Bảo mật RTC ([sl_offline_pin.c](src/sl_offline_pin.c))

### 4.1. Thuật toán Tweak-StartHour Feistel 30-bit Cycle-Walking (`V = 1`)
- **Khóa phiên theo giờ `T = floor(StartHour_UTC / 3600)`:**
  `K_T = HMAC-SHA256(k_pin, "PIN_TWEAK" || uint32_BE(device_id) || uint32_BE(T))`
- **Bản rõ 30-bit (`P`):** `[bit 29 = 0 (1b)] || [Duration (10b): 1..672 hoặc 0] || [PinType (2b)] || [AuthTag (17b)]`
  - `H_auth = HMAC-SHA256(K_T, "AUTH" || uint16_BE(d) || uint8(pin_type))`
  - `AuthTag = ((H_auth[0] << 16) | (H_auth[1] << 8) | H_auth[2]) & 0x1FFFFU`
- **Mạng Feistel 6 vòng (`i = 0..5`) & Cycle-Walking:**
  - `L = 15 bit`, `R = 15 bit` (`0x7FFFU`); vòng chẵn sửa `L`, vòng lẻ sửa `R` qua `HMAC-SHA256(K_T, "F" || uint8(i) || uint16_BE(half))`.
  - Lặp giải mã ngược tối đa `SL_MAX_CYCLE_WALK_STEPS = 64U` bước cho tới khi kết quả rơi vào `[0, 999999999]` (`bit 29 == 0`).

### 4.2. So sánh 3 loại Offline PIN

| Thuộc tính | `SL_PIN_TYPE_DURATION` (`0x00`) | `SL_PIN_TYPE_ONETIME` (`0x01`) | `SL_PIN_TYPE_PERMANENT` (`0x02`) |
| :--- | :--- | :--- | :--- |
| **Miền `Duration` (`d`)** | `1..672` giờ (tối đa 28 ngày) | `0` | `0` |
| **Điều kiện kích hoạt (Pha 2)** | `now_hour ∈ [T, T + 23]` (hoặc `T - 1` nếu phút `>= 58`) **và** `delta < d` | `now_hour ∈ [T, T + 23]` (`-1` nếu phút `>= 58`) | `now_hour ∈ [T, T + 23]` (`-1` nếu phút `>= 58`) |
| **Lưu NVS sau lần dùng đầu** | `Whitelist W` (`end_hour_utc = T + d`) | `Used OTP U` (`expire_hour_utc = T + 24`) | `Whitelist W` (`end_hour_utc = 0xFFFFFFFFU`) |
| **Tái sử dụng** | Nhiều lần tới `T + d` | Cấm dùng lại (`SL_ERR_REPLAY_DETECTED`) | Vô hạn (trừ khi vào `Blacklist B`) |
| **Khi `RTC_TAMPER`** | Bị chặn | Bị chặn | **Vẫn hợp lệ nếu đã nằm sẵn trong `W`** |

### 4.3. Luồng Xác thực 2 Pha, Rate-Limiting & `RTC_TAMPER`
1. **Rate-Limiting lũy tiến:** Kiếm tra `lockout_until_utc` trước mọi bước; sai `5` lần liên tiếp (`max_failed_tries`) khóa `60s` (`lockout_first_sec`), tái phạm khóa `300s` (`lockout_repeat_sec`); mở khóa đúng tự reset bộ đếm.
2. **Kiểm tra `RTC_TAMPER`:** Kích hoạt bất kỳ lúc nào một trong 4 điều kiện xảy ra:
   - `caller_rtc_trusted == false` (I2C DS3231 lỗi hoặc bit `OSF == 1`).
   - `now_utc_sec < SL_RTC_MIN_VALID_UTC` (`1767225600U` = `2026-01-01 00:00:00 UTC`).
   - `now_utc_sec < saved_utc` (tua lùi so với watermark NVS `"rtc_utc"`).
   - `(now_utc_sec - saved_utc) > SL_RTC_MAX_FUTURE_JUMP_SEC` (`31536000U` = `365` ngày).
   - *Phản ứng:* Ghi bền vững `"rtc_trust" = 0` vào NVS; từ chối `Duration`, `One-time` và tắt Pha 2 (`SL_ERR_RTC_TAMPER`); chỉ khôi phục qua `CMD_SYNC_TIME (0x21)` đã xác thực BLE.
3. **Pha 1 (`< 1 ms`, dọn rác hết hạn trước khi tra):** Tra theo đúng thứ tự **`Blacklist B` → `Used OTP U` → `Whitelist W`**.
4. **Pha 2 (`< 2 ms` khi `rtc_trusted == true`):** Thử giải mã trong cửa sổ `[now_hour - 23 .. now_hour]` (và `now_hour + 1` khi phút `>= 58`).
5. **Master PIN 6 chữ số (`sl_master_pin_verify()`):** Băm `PBKDF2-HMAC-SHA256` (`Salt = 16B`, `10,000` vòng), dùng chung bộ đếm lockout, hoạt động độc lập cả khi `RTC_TAMPER`.

---

## 5. Lưu trữ NVS & Audit Log 20B Hash-Chained ([sl_storage_nvs.c](src/sl_storage_nvs.c))

### 5.1. Tổ chức NVS Flash (3 Namespace độc lập, `nvs_commit()` tức thời)

| Namespace | Các khóa (`key`) | Dữ liệu & Giới hạn |
| :--- | :--- | :--- |
| **`"sl_sec"`** | `"seed"`, `"dev_id"`, `"mpin_salt"`, `"mpin_hash"`, `"rtc_utc"`, `"rtc_trust"`, `"anchor"` | `Master_Seed` (`32B`), `device_id` (`u32`), Master PIN (`16B + 32B`), RTC watermark + flag, `anchor_chain_hash` (`8B`) |
| **`"sl_pin"`** | `"wl"`, `"otp"`, `"bl"` | `Whitelist W` (max `199 × 16B = 3,184B`), `Used OTP U` (max `32 × 12B = 384B`), `Blacklist B` (max `32 × 12B = 384B`) |
| **`"sl_log"`** | `"hdr"`, `"ring"` | Ring header (`head`, `count`), Audit Log ring buffer (max `200 × 20B = 4,000B`) |

- **Bảo mật Flash (Dev vs Release):** Mặc định dev gọi `nvs_flash_init()` (**không đốt eFuse**). Khi build thương mại bật `CONFIG_SL_NVS_ENCRYPTION` → đọc khóa từ phân vùng `nvs_keys` (`4KB` tại `0xF000` trong [partitions.csv](../../partitions.csv)) và gọi `nvs_flash_secure_init(&sec_cfg)`.

### 5.2. Bản ghi Audit Log 20 Bytes & 9 `event_type`
- **Cấu trúc Little-Endian (`20B`):**
  `log_id (uint16_LE, 2B) || timestamp_utc (uint32_LE, 4B) || event_type (1B) || result_code (1B) || pin_short_id (4B) || chain_hash (8B)`
- **Công thức chuỗi băm:** `chain_hash = SHA-256(prev_chain_hash[8B] || record[0..11])[0..7]` (`genesis = 0x00 * 8`). Khi vòng đệm 200 bản ghi quay vòng ghi đè bản ghi cũ nhất, `chain_hash` của bản ghi bị đẩy ra được lưu vào `"anchor"` và gửi kèm `RESP_NONCE` để App kiểm chứng liên tục không đứt chuỗi.
- **9 `sl_log_event_t`:** `0x01 BLE_UNLOCK`, `0x02 PIN_UNLOCK`, `0x03 MASTER_PIN_UNLOCK`, `0x04 PIN_FAIL`, `0x05 LOCKOUT_TRIGGERED`, `0x06 BLE_REPLAY_REJECTED`, `0x07 PIN_REVOKED`, `0x08 RTC_TAMPER`, `0x09 DOOR_FORCED_OPEN`.

---

## 6. Giao diện API & Hướng dẫn Tích hợp cho `sl_core` / `main.c`

### 6.1. Tóm tắt API công khai
- **`sl_types.h`:** `sl_sec_get_version()`
- **`sl_crypto.h`:** `sl_crypto_derive_keys()`, `sl_crypto_random_bytes()`, `sl_crypto_hmac_sha256()`, `sl_crypto_etm_encrypt()`, `sl_crypto_etm_decrypt()`, `sl_crypto_pbkdf2_sha256()`, `sl_crypto_ct_equal()`
- **`sl_storage.h`:** `sl_storage_esp_nvs_get()` trả con trỏ `const sl_storage_if_t *` gồm 21 hàm (`init`, `save/load_master_seed`, `wipe_all_credentials`, `save/load_master_pin_hash`, `save/load_rtc_state`, `save/load_anchor_chain_hash`, `log_append`, `log_get_page`, `log_get_last_chain_hash`, `log_get_total_count`, `wl_find/upsert/purge_expired`, `otp_is_used/mark_used/purge_expired`, `bl_is_revoked/add`)
- **`sl_offline_pin.h`:** `sl_pin_init()`, `sl_pin_verify()`, `sl_master_pin_verify()`, `sl_pin_revoke()`, `sl_pin_reset_lockout()`, `sl_pin_deinit()`
- **`sl_ble_proto.h`:** `sl_ble_init()`, `sl_ble_attach_storage()`, `sl_ble_set_provision_state()`, `sl_ble_set_runtime_state()`, `sl_ble_on_connect()`, `sl_ble_on_disconnect()`, `sl_ble_on_mtu_changed()`, `sl_ble_on_rx_chunk()`, `sl_ble_update_keys()`, `sl_ble_deinit()`, `sl_audit_log_append()`
- **`sl_ble_gatt.h`:** `sl_ble_gatt_init()`, `sl_ble_gatt_send_notify()`, `sl_ble_gatt_start_adv()`, `sl_ble_gatt_stop_adv()`, `sl_ble_gatt_clear_bonds()`, `sl_ble_gatt_disconnect_and_clear_bonds()`, `sl_ble_gatt_has_bond()`

### 6.2. Quy trình đấu nối tối thiểu từ `app_main` / `sl_core`
1. **Khởi động hệ thống:**
   - Gọi `storage = sl_storage_esp_nvs_get(); storage->init();`
   - Gọi `storage->load_master_seed(seed, &dev_id)`: nếu `SL_OK` thì chạy `sl_crypto_derive_keys(seed, dev_id, &keys)` (`provisioned = true`) rồi zeroize `seed` trên stack; ngược lại để `keys = {0}`, `provisioned = false`, đọc `dev_id` từ 4 byte cuối MAC BLE (`esp_read_mac`).
   - Khởi tạo context tĩnh `sl_pin_ctx_t` bằng `sl_pin_init()` (cấu hình `5` lần, `60s`, `300s`).
   - Khởi tạo `sl_ble_ctx_t` bằng `sl_ble_init(&ble_ctx, &keys, &cbs)` với `cbs.send_notify = sl_ble_gatt_send_notify` và các callback phần cứng/FSM (`on_unlock`, `on_sync_time`, `on_change_master_pin`, `on_unpair` gọi `sl_ble_gatt_disconnect_and_clear_bonds()`); gắn storage bằng `sl_ble_attach_storage(&ble_ctx, storage)` và đặt trạng thái `sl_ble_set_provision_state(&ble_ctx, dev_id, setup_mode, provisioned)`.
   - Khởi chạy BLE bằng `sl_ble_gatt_init(&gatt_cfg)` (truyền `device_name = "SLOCK-XXXX"`, `&ble_ctx`, và `on_passkey_display` in lên OLED).
2. **Vận hành theo sự kiện FSM:**
   - Bấm nút Setup mặt trong: `sl_ble_set_provision_state(..., true, ...)` → `sl_ble_gatt_start_adv(SL_BLE_ADV_MODE_SETUP)`.
   - Đánh thức phím thường: `sl_ble_gatt_start_adv(SL_BLE_ADV_MODE_NORMAL)` + cập nhật telemetry trước khi kết nối qua `sl_ble_set_runtime_state(...)`.
   - Nhập xong `6` số + `#`: gọi `sl_master_pin_verify()` → nếu `SL_OK` ghi log `0x03` + `nvs_commit()` **trước khi** kích Servo MG996R (tránh Brownout Reset giữa lúc ghi Flash).
   - Nhập xong `9` số + `#`: gọi `sl_pin_verify()` → nếu `SL_OK` ghi log `0x02` **trước khi** kích Servo.
   - Factory Reset cứng khi mất điện thoại: gọi `storage->wipe_all_credentials()`, `sl_ble_gatt_clear_bonds()`, `sl_ble_deinit()` / reset `keys`, đưa về trạng thái `UNPROVISIONED`.

---

## 7. Build, Kiểm thử & Tuân thủ MISRA-C:2012

### Lệnh kiểm tra trên PC (tại `firmware/host_tests/`) & HIL
```bash
# 1. Host Unit Tests (C11 nghiêm ngặt + ASan + UBSan)
make -C firmware/host_tests clean test

# 2. Đo độ phủ nhánh & dòng lệnh (gcov)
make -C firmware/host_tests coverage

# 3. Kiểm tra tĩnh MISRA-C:2012 (sl_crypto.c, sl_offline_pin.c, sl_ble_proto.c, include/)
make -C firmware/host_tests misra

# 4. Đối chiếu thuật toán Python Reference Engine & 12 JSON Test Vectors
.venv/bin/pytest tools/ref_crypto/ -v

# 5. Kiểm thử NFR-06 Offline Loopback & Hardware-in-the-Loop (ESP32 thật cần cài bleak)
.venv/bin/python tools/hil_test/test_ble_hil.py --self-test
.venv/bin/python tools/hil_test/test_ble_hil.py --device SLOCK-C3D4 --provision

# 6. Build Firmware ESP32 (ESP-IDF v5.5.6)
cd firmware && idf.py build
```

### Kết quả kiểm chứng hiện tại
- **Host Unit Test (`make -C firmware/host_tests clean test`):** `37 Tests / 0 Failures / 0 Ignored` (`test_sanity`: `2`, `test_sl_crypto`: `11`, `test_sl_storage_mock`: `5`, `test_sl_offline_pin`: `10`, `test_sl_ble_proto`: `9`).
- **Coverage (`make -C firmware/host_tests coverage`):** `94.85%` trên `1067` dòng thực thi (`sl_crypto.c`: `89.95%` / `219`, `sl_offline_pin.c`: `96.66%` / `359`, `sl_ble_proto.c`: `95.71%` / `489`; `100.00%` nhánh được thực thi).
- **MISRA-C:2012 (`make -C firmware/host_tests misra`):** Thoát mã `0`.
- **Python Reference (`pytest tools/ref_crypto/ -v`):** `13 passed`.
- **HIL Attack Suite (`test_ble_hil.py --self-test`):** Đạt toàn bộ 4 kịch bản `NFR-06`, Provisioning `0x01`/`0x02`, Fallback Chunking `MTU = 23B`, và benchmark `50` bản ghi Audit Log `< 2.0s` ở chế độ loopback mô phỏng (`--device` trên mạch thật chạy sau khi ghép phần cứng và cài `bleak`).
- **ESP-IDF Firmware Build (`ESP-IDF v5.5.6`):** `Project build complete.` với **0 warning / 0 error** (`smartlock_firmware.bin` = `0x2e0b0` bytes).
