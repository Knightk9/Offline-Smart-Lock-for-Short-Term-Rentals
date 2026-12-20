# Project: Offline Smart Lock for Short-Term Rentals (`Smart_Lock`)
- **Mode:** `EMBEDDED_IOT_SECURITY` | **Security Level:** `RED`
- **Domain:** Embedded IoT & Security / Offline-First Smart Lock (ESP32 BLE + Keypad + Offline Feistel Time-PIN)
- **Stack:** ESP32-WROOM-32 (**ESP-IDF v5.x C + NimBLE + mbedTLS**) + **Flutter (Dart)** Owner App *(external repo)* + **Python 3.11+ (`pytest`)** Reference Crypto & HIL Tests

## 1. Problem Statement & Core Architecture
- **Problem:** Short-term rental hosts (homestays, serviced apartments) face manual key-handover costs, key duplication risks, and unstable Wi-Fi at room doors.
- **Reference Product:** `igloohome` (Deadbolt 2S / Go) — offline-first, BLE-managed, time-based PINs.
- **Input:**
  - **Keypad:** Fixed-length numeric PINs without decoy prefix — **6 digits + `#`** (Master PIN, PBKDF2) or **9 digits + `#`** (Offline 30-bit Feistel Time-PIN: Duration / One-time / Permanent).
  - **BLE (Owner-Only, `Max Bonds = 1`):** 2-layer security — Link-layer Bonding (`LE SC` + 6-digit OLED Passkey + `ENC_MITM`) + Application-layer `Encrypt-then-MAC` (`AES-128-CBC` + `HMAC-SHA256` + 16B single-use `Nonce`).
- **Output:** Lock actuation, SSD1306 OLED status, Buzzer feedback, and 20B SHA-256 Hash-Chained Circular Audit Log (200 entries in NVS + `anchor_chain_hash[8B]`).

### Logic Flow
- **Offline PIN:** `[Keypad (6d / 9d + #)]` -> `[Lockout & DS3231 RTC Integrity Check]` -> `[PBKDF2 OR Feistel Phase 1 (B -> U -> W) -> Phase 2 (24h Window)]` -> `[Unlock + Audit Log]`
- **BLE Owner Sync:** `[Flutter App]` <-> `[LE SC + OLED Passkey]` <-> `[CMD_HELLO -> 16B Nonce]` <-> `[AES-128-CBC + HMAC-SHA256]` <-> `[Unlock, Sync RTC, Blacklist PIN, Get Logs, Unpair]`

## 2. Consolidated Repo Map
- **`SPEC.md`**: Single source of truth (includes merged v1.0 decision baseline & tracked drift notes).
- **`GEMINI.md`**: Project workflow & agent execution rules.
- **`Bao_cao_Cuoi_ky_SmartLock_HUST_v4.docx`**: Latest final engineering report (as-built v4).
- **`firmware/`**: Active ESP-IDF v5.x firmware (`components/sl_hal/`, `components/sl_sec/`, `main/`, `host_tests/`).
- **`tools/`**: Python reference crypto & vector generator (`ref_crypto/`), BLE HIL test (`hil_test/`), demo PIN CLI (`demo/`).
- **`tests/vectors/crypto_vectors_v1.json`**: Shared cross-language JSON Test Vectors (C / Python / Dart).
- **`docs/`**:
  - `HARDWARE_AND_HAL.md`: Unified hardware wiring revisions, GPIO map & `sl_hal.h` API reference.
  - `misra_deviations.md`: Unified MISRA-C:2012 coding standard, security rules & `sl_sec` deviation log.
  - `HUONG_DAN_CHAY_DEMO.md`: Build, flash & demo execution guide.
  - `ThietKeHeThong_FSM/`: `SoDoKhoiChucNang.md`, `ThietKe_FSM.md`, `images/`, `view_diagrams.html`.
  - `diagrams/`: Draw.io XML & PNG figure sources for the final report.
  - `report/`: `Smart_Lock_Presentation_HUST.pptx` & `Slide_Notes_Smart_Lock.md`.

## 3. Verification Commands
- **Python reference & vector tests:** `pytest tools/ref_crypto/test_ref_crypto.py -v`
- **C Host unit tests (`sl_sec`):** `make -C firmware/host_tests`
- **ESP32 firmware build:** `idf.py -C firmware build`
- **BLE HIL test:** `python3 tools/hil_test/test_ble_hil.py --device SLOCK-XXXX`

## 4. Team Roles
- **Member 1 (Hardware & ESP-IDF HAL):** Pinout, wiring, `sl_hal` drivers (`i2c_master`, SSD1306, DS3231, Keypad, Motor, Buzzer, Deep-sleep).
- **Member 2 (Flutter Owner App):** `flutter_blue_plus`, `pointycastle`, `flutter_secure_storage` (external repo).
- **Member 3 (Core FSM & System Architecture):** `lock_fsm` (7 states), `app_ble_bridge`, `RTC_TAMPER` orchestration, block diagrams.
- **Member 4 (Security, Crypto, BLE & Testing):** `sl_sec` (`sl_crypto`, `sl_offline_pin`, `sl_ble_proto`, `sl_ble_gatt`, `sl_storage_nvs`), Python ref engine, test vectors & attack tests.

> [!NOTE]
> Hardware wiring currently has 3 tracked revisions (active `sl_hal` TTP229 vs Dec 18 3×4 vs Report v4 streamlined). See `docs/HARDWARE_AND_HAL.md` and `SPEC.md` §10.2 before modifying firmware.
