# System Architecture: Offline Smart Lock (Smart_lock)
STATUS: APPROVED_ARCHITECTURE_BASELINE
UPDATED_DATE: 2026-12-12
DECISION_REF: `quyet_dinh_chot_spec_v1.md`

## 1. System Overview & Architectural Boundaries
- **Goal:** Build an offline-first, one-way smart door lock for short-term rentals (modeled after `igloohome`), supporting remote time-based/one-time/permanent PIN generation without Wi-Fi on the lock, and secure Owner-Only BLE synchronization.
- **Tech Stack:**
  - **Lock Firmware (TV1, TV3, TV4):** Pure C on **ESP-IDF v5.x + NimBLE + mbedTLS** (ESP32-WROOM-32, HW AES/SHA/TRNG).
  - **Host Mobile App (TV2):** **Flutter (Dart)** using `flutter_blue_plus` (BLE), `pointycastle` (crypto), and `flutter_secure_storage` (Android Keystore / iOS Keychain).
  - **Reference Crypto & Verification (TV4):** **Python 3.11+ (`pytest`)** Reference Crypto Engine generating shared JSON Test Vectors for 100% cross-language parity (C / Dart / Python) and 4 automated security attack tests.
- **Modularity (`NFR-06`):** Strictly separated into 4 layers to enable parallel development by 4 members:
  1. **Hardware Abstraction Layer (HAL) [Member 1]:** ESP-IDF v5.x wrappers on a single shared `driver/i2c_master.h` bus for SSD1306 OLED (`espressif/esp_lcd_ssd1306`) and DS3231 RTC (Unix UTC+0 + `OSF` flag), plus custom 4×4 Keypad (`driver/gpio.h` + `esp_sleep.h` `EXT1`), Servo MG996R (`driver/ledc.h` + MOSFET power cut), Buzzer/LED, Reed Switch Door Sensor (`50 ms` debounce), Setup Button, and calibrated Battery ADC (`ADC1`).
  2. **Security & Crypto Layer [Member 4]:** HKDF-SHA256 key derivation (`K_ENC`, `K_MAC`, `K_PIN`), Offline Time-PIN **30-bit Balanced Feistel (`15b + 15b`) with Cycle-Walking (`V=1`, 17-bit AuthTag)**, Hybrid BLE Encrypt-then-MAC (`AES-128-CBC` + `HMAC-SHA256` + 16B single-use `Nonce`), PBKDF2-HMAC-SHA256 Master PIN, 20-byte Hash-Chained Audit Log, and DS3231 RTC Tamper Detection.
  3. **Core FSM & Storage Layer [Member 3]:** Main state machine (`SLEEP`, `INPUT`, `VERIFY`, `UNLOCK`, `LOCKOUT`, `SETUP_PROVISION`, `BLE_SYNC`), 6-digit Master PIN vs 9-digit Offline Time-PIN routing, progressive `60s -> 300s` lockout, NVS storage (`W <= 199`, `U <= 32`, `B <= 32`, Circular Audit Log `200` entries + `anchor_chain_hash`), and 5-second Auto-Relock.
  4. **Host Flutter App & BLE Client [Member 2]:** Owner-Only BLE provisioning & bonding (`LE SC` + 6-digit Passkey on OLED), offline Feistel PIN generator (Duration / One-time / Permanent), encrypted BLE commands (`CMD_UNLOCK`, `CMD_SYNC_TIME`, `CMD_GET_LOGS`, `CMD_CHANGE_MASTER_PIN`, `CMD_BLACKLIST_PIN`, `CMD_UNPAIR`), hash-chain log verification, guest identity mapping (`pin_short_id`), and security alert dashboard.

## 2. Core Data Flows
### A. Initial Provisioning & Owner-Only Bonding (`FR-06`)
1. Owner presses the internal physical Setup Button -> ESP32 enters `UNPROVISIONED_SETUP` (`0x00`), displays a 6-digit Passkey on OLED, and advertises BLE.
2. Flutter App connects, completes OS Bonding (**LE Secure Connections + Passkey + `ENC_MITM`**, `Max Bonds = 1`), and sends `CMD_PROVISION_INIT (0x01)`.
3. ESP32 generates `Master_Seed (32B)` via HW TRNG (`esp_fill_random`) and returns `RESP_PROVISION_SEED (0x81)` containing `master_seed (32B) || confirm_nonce (16B) || device_id (4B, uint32_LE)` = 52B.
4. Both sides derive `K_ENC (16B)`, `K_MAC (32B)`, and `K_PIN (32B)` via `HKDF-SHA256(salt = uint32_BE(device_id))`.
5. App proves possession via encrypted `CMD_PROVISION_CONFIRM (0x02)` and synchronizes `UTC+0` via `CMD_SYNC_TIME (0x21)`.

### B. Offline Time-PIN Generation & Verification (`FR-07`, `FR-08`, `FR-12`)
1. **Flutter App (Offline):** Computes `K_T = HMAC-SHA256(K_PIN, "PIN_TWEAK" || uint32_BE(device_id) || uint32_BE(T))`, packs 30-bit plaintext (`0 || Duration[10b] || PinType[2b] || AuthTag[17b]`), runs 6-round Feistel (`15b + 15b`) with Cycle-Walking to produce a 9-digit PIN (`000000000..999999999`). Stores `PinHash_8B[0..3] -> Guest Name` locally.
2. **Lock Keypad:** User wakes lock, enters either **6 digits + `#`** (Master PIN) or **9 digits + `#`** (Offline Time-PIN). No Decoy PIN prefix is used.
3. **Lock Verification:**
   - Checks Lockout state (`60s -> 300s` after 5 consecutive failures) and DS3231 RTC integrity (`rtc_trusted`).
   - **Master PIN (6 digits):** Verified against NVS `PBKDF2-HMAC-SHA256` (`16B salt`, `10,000 iterations`, `32B dkLen`). Always allowed even during `RTC_TAMPER`.
   - **Offline Time-PIN (9 digits):**
     - **Phase 1 (Cache/Revocation Lookup):** Computes `PinHash_8B = Trunc_8(SHA-256(K_PIN || uint32_BE(C)))`. Rejects immediately if in Used One-time set `U` or Blacklist `B`. If in Active Whitelist `W`, permits `Permanent` (even during `RTC_TAMPER`) or `Duration` (when `rtc_trusted == true && t_now < EndHour`).
     - **Phase 2 (24-Hour Activation Window):** Only runs when `rtc_trusted == true`. Searches `T` across `[t_now - 23 .. t_now]` (24 hours), decrypts 6-round Feistel with Cycle-Walking, verifies 17-bit `AuthTag` and duration bounds, then activates into `U` (One-time) or `W` (Duration/Permanent).
4. **Actuation & Logging:** On valid PIN -> powers Servo via MOSFET, unlocks bolt (`< 1.0s`), appends 20B hash-chained record to NVS ring buffer, and auto-relocks **5 seconds** after the Reed Switch confirms door closure.

### C. Hybrid Secure BLE Sync & Audit (`FR-09`, `FR-10`, `FR-11`, `FR-13`)
1. **Link Layer:** OS Bonding (`LE SC` + `AES-CCM` + `ENC_MITM`) protects radio traffic and restricts connections to the single bonded Owner phone.
2. **Application Layer (Tunnel GATT):** Custom Service `7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F` with `RX_CMD (7A100002-...)` and `TX_RESP (7A100003-..., Notify)`.
3. **Session Flow:** App sends `CMD_HELLO (0x10)` -> Lock returns fresh 16B `Nonce` (`RESP_NONCE 0x90`, valid `< 10s`, single-use) + status/anchor info -> App sends `Encrypt-then-MAC` command (`Header[4B] || IV[16B] || Ciphertext || HMAC_Tag[16B]`).
4. **Paginated Log Pull (`CMD_GET_LOGS 0x22`):** Pulls **6 records/page** (20B/record -> 164B BLE frame < 182B, single Notify at `MTU >= 185B`) using `(start_idx, max_count)`. App verifies the `SHA-256` hash-chain from `genesis_chain_hash` or `anchor_chain_hash[8B]`, maps `pin_short_id` to Guest Name, and surfaces tamper/lockout/battery alerts.

## 3. Security & Tamper Controls
- **Hybrid BLE Security (`FR-11`):** OS Bonding (`LE SC` + Passkey) + Application `AES-128-CBC` + `HMAC-SHA256` (constant-time verify) + 16B single-use `Nonce` + `IS_RESPONSE` direction binding.
- **Keypad Rate-Limiting (`FR-12`):** Progressive lockout `60s -> 300s` after 5 consecutive failures with buzzer alarm and `LOCKOUT_TRIGGERED` audit event.
- **Storage Integrity (`FR-13`):** No plaintext Master PIN (`PBKDF2-HMAC-SHA256`), no plaintext guest PINs (`PinHash_8B`), 20B hash-chained circular Audit Log (`200` entries) with `anchor_chain_hash[8B]`.
- **DS3231 RTC Tamper Protection (`FR-14`):** 3-step defense (I2C failure, `OSF` bit 7 in reg `0x0F`, and NVS monotonic watermark `last_valid_utc`). On tamper: persists `rtc_trusted = false`, logs `EVENT_RTC_TAMPER (0x08)`, blocks `Duration`/`One-time` PINs and Phase 2 activation, while keeping `Permanent` active PINs, Master PIN, and Owner BLE operational until authenticated `CMD_SYNC_TIME` recovers the clock.
- **Hardware Trust Boundary:** All PIN, Nonce, HMAC, and RTC checks run strictly inside ESP32; no plaintext unlock commands over UART/Serial.

## 4. Technical Constraints & Acceptance Criteria
- [ ] **100% Byte-for-Byte Parity (`NFR-04`):** C (ESP32), Dart (Flutter), and Python (Reference) pass identical JSON Test Vectors for HKDF, 30-bit Feistel Cycle-Walking, BLE Encrypt-then-MAC, and Audit Log Hash-Chain.
- [ ] **Latency (`NFR-01`):** Keypad unlock `< 1.0s` from `#` press to bolt actuation; BLE sync of 50 audit log entries `< 5.0s` (~9 pages).
- [ ] **Offline Operation (`NFR-02`):** 100% offline door access and logging without Wi-Fi or BLE.
- [ ] **Attack Verification (`NFR-06`):** Passes all 4 automated/hardware attack scenarios: BLE replay/tampering, 5× brute-force lockout, audit log memory tampering, and DS3231 RTC battery/clock tampering.
