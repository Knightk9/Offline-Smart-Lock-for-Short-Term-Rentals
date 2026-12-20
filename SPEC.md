# Technical Specification: Offline Smart Lock (`Smart_lock`)

- **STATUS:** `APPROVED`
- **VERSION:** `v1.0`
- **UPDATED_DATE:** `2026-12-12`
- **DECISION_BASELINE:** `quyet_dinh_chot_spec_v1.md`, `problem/problem_12_12_2026.md`
- **SECURITY_LEVEL:** `RED`

---

## 1. Platform Stack & Byte-Order Contract

### 1.1 Implementation Stack

| Component                          | Owner         | Stack & Fixed Libraries                                                                                               |
| :--------------------------------- | :------------ | :-------------------------------------------------------------------------------------------------------------------- |
| **Lock Firmware**            | TV1, TV3, TV4 | Pure C on **ESP-IDF v5.x** + `esp_nimble` + `mbedtls` (HW AES/SHA/TRNG)                                     |
| **Owner Mobile App**         | TV2           | **Flutter (Dart)**: `flutter_blue_plus`, `pointycastle`, `flutter_secure_storage`                         |
| **Reference Engine & Tests** | TV4           | **Python 3.11+** (`pytest`, `cryptography`) — generates shared JSON Test Vectors & runs 4 attack scenarios |

### 1.2 Endianness Contract (Strict)

1. **BLE Binary Payloads (Wire Format):** **Little-Endian (LE)** for all multi-byte integers (`device_id`, `batt_mv`, `log_id`, `timestamp_utc`, `start_idx`, `expire_hour_utc`).
2. **Cryptographic Inputs (HKDF, HMAC, Feistel, `PinHash_8B`):** **Big-Endian (BE / Network Byte Order)** for all integer fields serialized into hash/HMAC inputs (`DeviceID`, `T`, `d`, `L`, `R`, `C`).
3. **BLE Frame HMAC:** Computed over the exact raw wire bytes (`Header[4B] || Nonce[16B] || IV[16B] || Ciphertext[PayloadLen]`).

---

## 2. Cryptographic Specification

### 2.1 Master Key Hierarchy (HKDF-SHA256, RFC 5869)

- **Root Secret:** `Master_Seed` (32 bytes), generated on **ESP32** using `esp_fill_random()` (HW TRNG) during provisioning.
- **`device_id` (`uint32`):** Last 4 bytes of ESP32 BLE MAC address.
- **HKDF Salt:** `salt = uint32_BE(device_id)` (4 bytes).
- **Derived Keys:**
  - `K_ENC` (16 bytes): `HKDF-SHA256(ikm=Master_Seed, salt=uint32_BE(device_id), info=b"BLE_ENC_V1", L=16)`
  - `K_MAC` (32 bytes): `HKDF-SHA256(ikm=Master_Seed, salt=uint32_BE(device_id), info=b"BLE_MAC_V1", L=32)`
  - `K_PIN` (32 bytes): `HKDF-SHA256(ikm=Master_Seed, salt=uint32_BE(device_id), info=b"PIN_FEISTEL_V1", L=32)`

### 2.2 Offline Time-PIN Algorithm (30-bit Balanced Feistel + Cycle-Walking)

- **Compile-time Constants:** `use_cycle_walking = true`, `enable_variance = false` (`V = 1`), `ROUNDS = 6`, output domain `0 .. 999,999,999` (zero-padded 9-digit ASCII PIN).
- **Time Unit:** `T = floor(unix_utc_seconds / 3600)` (`uint32`, hours since Unix Epoch).
- **Session Tweak Key:**
  ```text
  K_T = HMAC-SHA256(K_PIN, b"PIN_TWEAK" || uint32_BE(device_id) || uint32_BE(T))
  ```
- **30-bit Plaintext `P` Layout (MSB -> LSB):**
  - Bit `29` (1 bit): Fixed padding `0`.
  - Bits `28..19` (10 bits): `d` (`Duration` in hours: `1..672` for Duration; `0` for One-time/Permanent).
  - Bits `18..17` (2 bits): `type` (`0b00` = Duration, `0b01` = One-time, `0b10` = Permanent; `0b11` reserved/invalid).
  - Bits `16..0` (17 bits): `AuthTag`:
    ```text
    H_auth  = HMAC-SHA256(K_T, b"AUTH" || uint16_BE(d) || uint8(type))
    AuthTag = ((H_auth[0] << 16) | (H_auth[1] << 8) | H_auth[2]) & 0x1FFFF
    ```
- **6-Round Balanced Feistel (`15b + 15b`) Encryption:**
  - Split `X` into `L = (X >> 15) & 0x7FFF`, `R = X & 0x7FFF`.
  - For `i = 0 .. 5`:
    - If `i` is even (`0, 2, 4`): `H = HMAC-SHA256(K_T, b"F" || uint8(i) || uint16_BE(R))`; `L = L ^ (((H[0] << 8) | H[1]) & 0x7FFF)`.
    - If `i` is odd (`1, 3, 5`): `H = HMAC-SHA256(K_T, b"F" || uint8(i) || uint16_BE(L))`; `R = R ^ (((H[0] << 8) | H[1]) & 0x7FFF)`.
  - Recombine `Y = (L << 15) | R`.
  - **Cycle-Walking:** Start with `X = P`. Repeat full 6-round encryption (`X = Enc6(X)`) until `X < 1,000,000,000`. Final `C = X` (9-digit PIN).
- **Decryption:** Repeat inverse 6-round Feistel (`i = 5 .. 0`, exact reverse order) on `X = C` until `X < 1,000,000,000`, yielding candidate `P'`. Validate `bit 29 == 0`, valid `type`, valid `d`, and constant-time `AuthTag' == AuthTag`.

### 2.3 PIN Privacy Hash (`PinHash_8B`) & Master PIN Storage

- **Offline PIN Hash (Unified Formula):**
  ```text
  PinHash_8B   = SHA-256(K_PIN || uint32_BE(C))[0..7]   // 8 bytes
  pin_short_id = PinHash_8B[0..3]                       // 4 bytes (Audit Log & Guest Mapping)
  ```
- **Master PIN (6 digits, fixed):**
  - Stored in NVS as `PBKDF2-HMAC-SHA256(password=ascii_6B, salt=trng_16B, iterations=10000, dkLen=32)` via `mbedtls_pkcs5_pbkdf2_hmac_ext()`. Verified in constant time.

---

## 3. BLE GATT Profile & Binary Protocol (`v1.0`)

### 3.1 GAP & GATT Profile (Owner-Only, `Max Bonds = 1`)

- **Link-Layer Security:** BLE 4.2 **LE Secure Connections (`LE SC`) + 6-digit Passkey on OLED + `ENC_MITM`**.
- **Advertising:** Flags `0x06`, Complete 128-bit Service UUID, Manufacturer Data `0xFFFF || StateFlag` (`0x00 = UNPROVISIONED_SETUP`, `0x01 = PROVISIONED_NORMAL`), 30-second window after wakeup.
- **Tunnel GATT Service:**
  - Service UUID: `7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F`
  - `RX_CMD` (Write / Write-No-Resp, `ENC_MITM`): `7A100002-4E2B-4C8F-9A3D-8F1C2B3D4E5F`
  - `TX_RESP` (Notify, `ENC_MITM`, CCCD `0x2902`): `7A100003-4E2B-4C8F-9A3D-8F1C2B3D4E5F`
- **Target MTU:** App requests `MTU = 247`; minimum single-packet MTU is `185B` (`ATT payload = 182B`). Fallback 2-byte chunking (`ChunkIdx[1B] || TotalChunks[1B]`, max 10 chunks, 3s timeout) applies only if negotiated `MTU < 185B`.

### 3.2 Unified Frame Format

- **Header (4 Bytes):** `Ver (0x01) || Opcode (1B) || Flags (1B) || PayloadLen (1B)`
  - `Flags` bitmask: `bit 0 (0x01) = ENCRYPTED`, `bit 1 (0x02) = IS_RESPONSE`, `bit 2 (0x04) = HAS_MORE`.
- **Mode A (`Flags.ENCRYPTED = 0`):** Allowed **ONLY** for `CMD_PROVISION_INIT (0x01)`, `RESP_PROVISION_SEED (0x81)`, `CMD_HELLO (0x10)`, `RESP_NONCE (0x90)`, and early `RESP_ERR (0xFF)`.
- **Mode B (`Flags.ENCRYPTED = 1`, Encrypt-then-MAC):**
  ```text
  Frame = Header[4B] || IV[16B] || Ciphertext[PayloadLen] || HMAC_Tag[16B]
  ```

  - `Ciphertext = AES-128-CBC(K_ENC, IV, PKCS#7(Plaintext))` (`PayloadLen` multiple of 16, `16..128B`).
  - `HMAC_Tag = HMAC-SHA256(K_MAC, Header[4B] || Nonce[16B] || IV[16B] || Ciphertext)[0..15]`.
  - `Nonce` is 16 bytes from HW TRNG, valid `< 10 seconds`, single-use (wiped immediately after verification).

### 3.3 Unified Opcode Table

| Opcode   | Name                      | Dir       | Mode | Payload (Little-Endian)                                                                         |
| :------- | :------------------------ | :-------- | :--- | :---------------------------------------------------------------------------------------------- |
| `0x01` | `CMD_PROVISION_INIT`    | App→Lock | A    | Empty (`0B`); requires Lock in `SETUP` state                                                |
| `0x81` | `RESP_PROVISION_SEED`   | Lock→App | A    | `master_seed[32B] \|\| confirm_nonce[16B] \|\| device_id[4B, uint32_LE]` (`52B`)                |
| `0x02` | `CMD_PROVISION_CONFIRM` | App→Lock | B    | `confirm_magic (0x4F4B3031, 4B)` encrypted/MAC'd using `confirm_nonce`                      |
| `0x10` | `CMD_HELLO`             | App→Lock | A    | Empty (`0B`)                                                                                  |
| `0x90` | `RESP_NONCE`            | Lock→App | A    | `nonce[16B] \|\| lock_state[1B] \|\| rtc_trusted[1B] \|\| anchor_chain_hash[8B]` (`26B`)          |
| `0x20` | `CMD_UNLOCK`            | App→Lock | B    | `action (0x01, 1B) \|\| reserved[3B]`                                                           |
| `0x21` | `CMD_SYNC_TIME`         | App→Lock | B    | `unix_utc[4B, uint32_LE]` (writes DS3231, clears `OSF`, restores `rtc_trusted = true`)    |
| `0x22` | `CMD_GET_LOGS`          | App→Lock | B    | `start_idx[2B, uint16_LE] \|\| max_count[1B]` (max `6` records/page)                          |
| `0xA2` | `RESP_LOGS`             | Lock→App | B    | `total_logs[2B] \|\| returned_count[1B] \|\| oldest_log_id[2B] \|\| reserved[1B] \|\| records[N*20B]` |
| `0x23` | `CMD_CHANGE_MASTER_PIN` | App→Lock | B    | `new_pin_ascii[6B]` (digits `'0'..'9'`)                                                     |
| `0x24` | `CMD_BLACKLIST_PIN`     | App→Lock | B    | `pin_hash[8B] \|\| expire_hour_utc[4B, uint32_LE]` (`12B`)                                    |
| `0x30` | `CMD_UNPAIR`            | App→Lock | B    | `magic (0x554E5052 = "UNPR", 4B)` (wipes `Master_Seed`, keys & Bond on both ends)           |
| `0x80` | `RESP_OK`               | Lock→App | B    | `ack_opcode[1B] \|\| lock_state[1B] \|\| batt_mv[2B, uint16_LE] \|\| unix_utc[4B, uint32_LE]`       |
| `0xFF` | `RESP_ERR`              | Lock→App | A/B  | `err_code[1B]` (`0x01`..`0x08`)                                                           |

- **Error Codes:** `0x01 ERR_INVALID_FRAME`, `0x02 ERR_NONCE_INVALID`, `0x03 ERR_HMAC_FAILED`, `0x04 ERR_DECRYPT_FAILED`, `0x05 ERR_INVALID_STATE`, `0x06 ERR_STORAGE_FAIL`, `0x07 ERR_MOTOR_JAM`, `0x08 ERR_RATE_LIMITED` (disconnect after 3 consecutive HMAC/Frame failures).

---

## 4. Audit Log (20-Byte Hash-Chained Ring Buffer)

- **Capacity:** `200` records in NVS circular buffer (`4,000` bytes).
- **Record Layout (20 Bytes, Fixed, Little-Endian):**
  - `log_id` (`2B`, `uint16_LE`, monotonic)
  - `timestamp_utc` (`4B`, `uint32_LE`)
  - `event_type` (`1B`, `uint8`)
  - `result_code` (`1B`, `uint8`; `0x00 = OK`, non-zero = error/reason)
  - `pin_short_id` (`4B`: `PinHash_8B[0..3]` for PIN events, or `batt_mv (uint16_LE) || 0x0000` for BLE events)
  - `chain_hash` (`8B`): `SHA-256(prev_chain_hash[8B] || record_bytes[0..11])[0..7]`
- **Genesis & Wrap-Around Integrity:**
  - `genesis_chain_hash` (before `log_id = 0`) = `0x00 * 8`.
  - When record `201` overwrites the oldest slot, ESP32 saves the overwritten record's `chain_hash[8B]` into NVS `anchor_chain_hash[8B]` and returns it in `RESP_NONCE (0x90)` so the App verifies continuity without broken chains.
- **Pagination Budget:** `6 records/page` = `120B + 6B metadata = 126B plaintext` -> `128B ciphertext` -> `4 + 16 + 128 + 16 = 164B < 182B` (single Notify at `MTU >= 185B`; 50 logs = 9 pages `< 2s`).
- **`event_type` Codes:**
  - `0x01 BLE_UNLOCK`, `0x02 PIN_UNLOCK`, `0x03 MASTER_PIN_UNLOCK`, `0x04 PIN_FAIL`, `0x05 LOCKOUT_TRIGGERED`, `0x06 BLE_REPLAY_REJECTED`, `0x07 PIN_REVOKED`, `0x08 RTC_TAMPER`, `0x09 DOOR_FORCED_OPEN`.

---

## 5. DS3231 RTC Tamper Defense (`FR-14`)

1. **Detection (runs on boot and before every PIN verification):**
   - I2C read NACK/timeout -> `RTC_TAMPER`.
   - DS3231 Status Register `0x0F` bit 7 (`OSF == 1`) -> `RTC_TAMPER`.
   - NVS Monotonic Watermark (`last_valid_utc`, updated hourly while awake, on every unlock, and on `CMD_SYNC_TIME`): `now_utc < last_valid_utc`, or `now_utc < 1767225600` (`2026-01-01T00:00:00Z`), or forward jump `> 365 days` without `CMD_SYNC_TIME` -> `RTC_TAMPER`.
2. **Safe Fail-Closed Reaction:**
   - Persist `rtc_trusted = false` in NVS, append `0x08 (RTC_TAMPER)` log, display `RTC ERR - SYNC BLE` on OLED.
   - **Blocked:** All `Duration` and `One-time` PINs, and Phase 2 (24-hour window activation).
   - **Allowed:** Already-active `Permanent` PINs in Whitelist `W`, 6-digit Master PIN, Owner BLE (`CMD_UNLOCK`), and mechanical backup key.
3. **Authenticated Recovery:**
   - Only authenticated `CMD_SYNC_TIME (0x21)` writes new UTC to DS3231, clears `OSF = 0`, updates `last_valid_utc = new_utc`, and restores `rtc_trusted = true`.

---

## 6. Core FSM, Keypad Rules & NVS Layout (Member 3)

- **States:** `SLEEP`, `INPUT`, `VERIFY`, `UNLOCK`, `LOCKOUT`, `SETUP_PROVISION`, `BLE_SYNC`.
- **Keypad Parsing (No Decoy PIN):**
  - Wake lock via keypress (or `*`), then enter digits + `#` (`*` clears buffer):
    - **6 digits + `#`** -> Master PIN verification (`PBKDF2-HMAC-SHA256`).
    - **9 digits + `#`** -> Offline Time-PIN verification (Phase 1: check `U` -> `B` -> `W`; Phase 2: 24-hour Feistel search `[t_now - 23 .. t_now]` if `rtc_trusted == true`).
    - Any other length -> immediate `PIN_FAIL`.
- **Progressive Lockout (`FR-12`):** 5 consecutive failures -> `60s` lockout + buzzer + `0x05 LOCKOUT_TRIGGERED`. Next 5 consecutive failures without a valid unlock -> `300s` lockout for all subsequent streaks.
- **Auto-Relock (`FR-03`):** Lock automatically actuates bolt **5 seconds** after Reed Switch confirms door closed (`50 ms` debounce).
- **NVS Storage Quotas:**
  - Active Whitelist `W`: max `199` entries (`PinHash_8B[8B] || EndHour[4B] || PinType[1B] || pad[3B]` = `16B/entry`).
  - Used One-time Set `U`: max `32` entries (`PinHash_8B[8B] || ExpireHour[4B]` = `12B/entry`).
  - Blacklist `B`: max `32` entries (`PinHash_8B[8B] || ExpireHour[4B]` = `12B/entry`).
  - Audit Log Ring Buffer: `200` entries (`20B/entry`) + `anchor_chain_hash[8B]`.
  - *Dev Safety Policy:* Do **not** burn hardware Flash/NVS Encryption eFuses on dev boards during the 14-day sprint (see `problem/problem_12_12_2026.md`).

---

## 7. Hardware Abstraction Layer (HAL) & Verified ESP32 Pinout (Member 1)

### 7.1 ESP-IDF v5.x Drivers (Unified `driver/i2c_master.h`)

| Subsystem              | ESP-IDF v5.x Driver / Component                            | Notes                                            |
| :--------------------- | :--------------------------------------------------------- | :----------------------------------------------- |
| Keypad 4×4 + Wakeup   | `driver/gpio.h` + `esp_sleep.h` (`EXT1`)             | Custom ~80-LOC matrix scanner; RTC GPIOs only    |
| OLED SSD1306 (128×64) | `espressif/esp_lcd_ssd1306` on `driver/i2c_master.h`   | Built-in 8×8 bitmap font (no LVGL)              |
| DS3231 RTC             | Custom C driver (~100 LOC) on `driver/i2c_master.h`      | Shared I2C bus with OLED; BCD UTC + `OSF` bit  |
| Servo MG996R           | `driver/ledc.h` (50 Hz PWM) + `driver/gpio.h` (MOSFET) | Cut Servo 5V rail after move (0 mA hold)         |
| Buzzer & LEDs          | `driver/ledc.h` + `driver/gpio.h`                      | Status tones & tamper/lockout alarms             |
| Door Sensor (Reed)     | `driver/gpio.h` + `esp_timer.h`                        | Fixed `50 ms` software debounce                |
| Battery ADC            | `esp_adc/adc_oneshot.h` + `esp_adc/adc_cali.h`         | Calibrated `mV` reading on **ADC1 only** |

### 7.2 Verified ESP32-WROOM-32 GPIO Pinout Map

*(Avoids Flash `6–11`, UART0 `1, 3`, Strapping `0, 2, 5, 12, 15`, and BLE-conflicting `ADC2`)*

| Function                           | GPIO                                    | Electrical / Hardware Requirement                                          |
| :--------------------------------- | :-------------------------------------- | :------------------------------------------------------------------------- |
| I2C SDA / SCL (OLED + DS3231)      | `GPIO 21` / `GPIO 22`               | 4.7 kΩ pull-ups to 3.3V                                                   |
| Keypad Rows (Outputs, RTC)         | `GPIO 4, 13, 14, 27`                  | Held HIGH via `rtc_gpio_hold_en()` in sleep                              |
| Keypad Cols (Inputs, `EXT1` RTC) | `GPIO 25, 26, 32, 33`                 | Internal pull-downs (`EXT1_ANY_HIGH`)                                    |
| Servo MG996R PWM / MOSFET Gate     | `GPIO 18` / `GPIO 19`               | 10 kΩ pull-down on `GPIO 19`; isolated 5V/3A rail + `>= 1000 µF` cap |
| Buzzer / Green LED / Red LED       | `GPIO 23` / `GPIO 16` / `GPIO 17` | Current-limiting resistors                                                 |
| Battery Voltage ADC (`ADC1_CH6`) | `GPIO 34`                             | Input-only; resistor divider + 100 nF filter                               |
| Door Reed Switch                   | `GPIO 35`                             | Input-only; external 10 kΩ pull-up                                        |
| Internal Physical Setup Button     | `GPIO 36 (VP)`                        | Input-only; external 10 kΩ pull-up, active LOW                            |

### 7.3 Hardware & Trust Constraints

- Isolated Servo 5V/3A supply (e.g., 2S 18650 + Buck 5V/3A) separated from 3.3V LDO powering ESP32 + DS3231.
- External emergency 5V USB-C power port + mechanical backup key; battery compartment on interior side.
- **Trust Boundary:** Zero plaintext unlock commands accepted over UART/Serial; all verification runs inside ESP32.

---

## 8. Cross-Language API Contracts

- **ESP32 C (`sl_crypto.h`):**
  - `sl_err_t sl_crypto_hkdf_derive(const uint8_t master_seed[32], uint32_t device_id, sl_keys_t *out_keys);`
  - `sl_err_t sl_crypto_etm_encrypt(const uint8_t k_enc[16], const uint8_t k_mac[32], const uint8_t header[4], const uint8_t nonce[16], const uint8_t *pt, size_t pt_len, uint8_t out_iv[16], uint8_t *out_ct, size_t *out_ct_len, uint8_t out_tag[16]);`
  - `sl_err_t sl_crypto_etm_decrypt(const uint8_t k_enc[16], const uint8_t k_mac[32], const uint8_t header[4], const uint8_t nonce[16], const uint8_t iv[16], const uint8_t *ct, size_t ct_len, const uint8_t tag[16], uint8_t *out_pt, size_t *out_pt_len);`
- **Flutter Dart (`smartlock_crypto_engine.dart`):**
  - `Uint8List encryptBleFrame({required int opcode, required int flags, required Uint8List nonce, required Uint8List plaintext});`
  - `BleDecryptedFrame decryptBleFrame({required Uint8List rawFrame, required Uint8List nonce});`
  - `String generateOfflinePin({required int deviceId, required int startHourUtc, required int durationHours, required PinType type});`

---

## 9. Verification & Acceptance Criteria

1. **Shared JSON Test Vectors (`NFR-04`):** Python Reference Engine generates `tests/vectors/crypto_vectors_v1.json` covering HKDF, 30-bit Feistel Cycle-Walking (Duration/One-time/Permanent + cycle-walk edge cases), `PinHash_8B`, BLE Encrypt-then-MAC frames, and 20B Hash-Chained Logs (including ring wrap). C (`gcc` unit test), Dart (`flutter test`), and Python (`pytest`) must match **100% byte-for-byte**.
2. **4 Security Attack Scenarios (`NFR-06`):**
   - **Attack 1 (BLE Replay & Bit-Flip):** Replaying a captured `CMD_UNLOCK` or flipping 1 bit in Header/IV/Ciphertext/Tag -> rejected with `ERR_NONCE_INVALID` / `ERR_HMAC_FAILED`, logged as `0x06 BLE_REPLAY_REJECTED`.
   - **Attack 2 (Brute Force):** 5 consecutive wrong PINs -> `60s` lockout + buzzer + `0x05 LOCKOUT_TRIGGERED`; next 5 -> `300s`.
   - **Attack 3 (Audit Log Tampering):** Modifying 1 byte of a stored NVS log entry -> Flutter App hash-chain verifier immediately flags corruption.
   - **Attack 4 (DS3231 RTC Tampering):** Removing CR2032 battery (`OSF == 1`) or rolling clock backward -> `0x08 RTC_TAMPER` logged, `Duration`/`One-time` PINs blocked, `Permanent`/Master/BLE still operational until `CMD_SYNC_TIME`.
3. **Day 1–2 BLE Bonding Spike:** Verify `ESP32 NimBLE (LE SC + Passkey + ENC_MITM) <-> Flutter (flutter_blue_plus)` full `Provision -> Unlock -> Unpair -> Re-Provision` loop on target Android phone before UI development.

---

## 10. Consolidated Decision Log & Known Version Drift *(merged from `quyet_dinh_chot_spec_v1.md`)*

### 10.1 Locked v1.0 Design Decisions (Rationale)
1. **Endianness Split:** Little-Endian for BLE wire payloads & NVS structs (native to BLE GATT/ESP32/ARM); Big-Endian for HKDF/HMAC/Feistel inputs (RFC/NIST byte order).
2. **Removed `K_TOTP (20B)` & Decoy PIN:** Replaced completely by `K_PIN (32B)` (`HKDF info = "PIN_FEISTEL_V1"`) and fixed-length PIN routing (`6 digits + #` = Master PIN, `9 digits + #` = Offline Time-PIN).
3. **Provisioning Seed Origin:** **ESP32** generates `Master_Seed (32B)` via HW TRNG (`esp_fill_random`) and returns `master_seed || confirm_nonce || device_id (52B)` in `RESP_PROVISION_SEED`; App proves possession via `CMD_PROVISION_CONFIRM`.
4. **Explicit Crypto API Parameters:** `sl_crypto_etm_encrypt/decrypt` expose explicit `iv[16]`; Dart `encryptBleFrame/decryptBleFrame` expose explicit `nonce[16]` and `flags`.
5. **Feistel Compile-Time Configuration:** `use_cycle_walking = true`, `enable_variance = false` (`V = 1`) to maximize `AuthTag = 17-bit` (`FAR ≈ 1/62,893`, median brute-force time `≈ 21.8 days` under `300s` lockout).
6. **Hardware Trust Boundary:** Zero plaintext unlock commands over UART/Serial; all verification runs inside ESP32.

### 10.2 Open Drift Items to Reconcile in Next SPEC Revision
*(Tracked transparently between `SPEC.md` v1.0, active `firmware/`, and `Bao_cao_Cuoi_ky_SmartLock_HUST_v4.docx` — **do not edit firmware until resolved**)*
- **Hardware Revision (3 variants):** See unified table in [HARDWARE_AND_HAL.md](docs/HARDWARE_AND_HAL.md) (`SPEC.md` §7 lists Servo MG996R + 4×4; active `sl_hal` uses TTP229 + N20/TB6612 + MOSFET/Reed/ADC/LED; Report v4 uses 3×4 matrix + N20/TB6612 + Buzzer only without MOSFET/Reed/ADC/LED/mechanical key).
- **RTC Forward-Jump Threshold:** Earlier decision log wrote **`> 30 days`**, while `SPEC.md` §5 and Report v4 specify **`> 365 days`**.
- **Minute-58 Clock-Skew Compensation (`T + 1`):** Documented in Report v4 (add next hour candidate when `minute >= 58` in Phase 2); not yet reflected in `SPEC.md` §6.
- **BLE Reconnect Timing Mitigation (Android + NimBLE):** Documented in Report v4 Ch. IV §2.7 (ESP32 defers security & conn-param requests until post-encryption; Android delays 500 ms then serializes discover → notify → MTU 247); not yet added to `SPEC.md` §3.
- **Affected Fields When Dropping Peripherals:** `batt_mv` (`RESP_OK` & BLE Audit Log), `0x09 DOOR_FORCED_OPEN`, Reed-based 5s Auto-Relock, and `0x07 ERR_MOTOR_JAM` (no limit switch on GA12-N20).
- **Unlisted Persistent State & Defaults:** NVS storage slot for `lockout_until_utc`, default Master PIN behavior after real Provisioning (vs `SL_DEMO_MODE`), and Flutter local DB (`AES-256-GCM`) specification.
