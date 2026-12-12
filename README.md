# Project: Offline Smart Lock for Short-Term Rentals (Smart_lock)
- **Mode:** EMBEDDED_IOT_SECURITY | **Security Level:** RED
- **Domain & Signal (`Who`):** Embedded IoT & Security / Offline-First Smart Lock (ESP32 BLE + Keypad + Offline Feistel Time-PIN)
- **Environment & Stack (`When/Where`):** ESP32-WROOM-32 (**ESP-IDF v5.x C + NimBLE + mbedTLS**) + **Flutter (Dart)** Owner App + **Python 3.11+ (`pytest`)** Reference Crypto & Attack Tests — 2-Week Sprint (14 Days)

## 1. Problem Statement & Target SLA
- **Problem:** Short-term rental hosts (homestays, serviced apartments) face high manual key-handover costs, key loss/duplication risks, and unstable Wi-Fi at room doors.
- **Reference Product:** `igloohome` (Deadbolt 2S / Mortise 2) — offline-first, BLE-managed, time-based PINs.
- **Input:**
  - **Keypad (4×4):** Fixed-length numeric PINs without decoy prefix: **6 digits + `#`** (Master PIN) or **9 digits + `#`** (Offline Feistel Time-PIN: Duration / One-time / Permanent).
  - **BLE (Owner-Only, `Max Bonds = 1`):** Hybrid-secured packets — OS Bonding (`LE SC` + 6-digit OLED Passkey + `ENC_MITM`) + Application Layer `Encrypt-then-MAC` (`AES-128-CBC` + `HMAC-SHA256` + 16B `Nonce`).
- **Output:**
  - Lock actuator state (Servo MG996R with MOSFET power cut + 5s Auto-Relock via Reed Switch), Buzzer/LED feedback, SSD1306 OLED status, and 20B Hash-Chained Circular Audit Log (200 entries in NVS).
  - Flutter Owner App: Verified hash-chained audit logs mapped to guest identities (`pin_short_id`), battery voltage (`mV`), and security alerts.
- **Performance Budget (NFRs):**
  - Unlock response latency: `< 1.0s` from `#` Confirm key press to bolt actuation (`NFR-01`).
  - BLE sync latency: `< 5.0s` for a batch of 50 audit log entries (6 records/page, ~9 pages at `MTU >= 185B`) (`NFR-01`).
  - Storage: `200` circular audit log entries (`20B/entry`), `<= 199` Active Whitelist `W`, `<= 32` Used One-time `U`, `<= 32` Blacklist `B` (`NFR-03`).
  - Algorithm parity: `100%` byte-for-byte match across C (ESP32), Dart (Flutter), and Python (Reference) via shared JSON Test Vectors (`NFR-04`).

## 2. Logic Flow
### Offline Access & Verification Flow
`[Keypad Input (6d Master / 9d Time-PIN + #)]` -> `[Lockout & RTC Integrity Check]` -> `[PBKDF2 Master Check OR Feistel 30-bit Phase 1 (U/B/W) -> Phase 2 (24h Window)]` -> `[MOSFET + Servo Unlock + 20B Hash-Chained Log + 5s Auto-Relock]`

### BLE Management & Sync Flow
`[Flutter Owner App]` <-> `[OS Bonding (LE SC + OLED Passkey)]` <-> `[CMD_HELLO -> 16B Nonce]` <-> `[AES-128-CBC + HMAC-SHA256]` <-> `[Unlock, Sync RTC, Blacklist PIN, Pull 20B Hash-Chained Logs, Unpair]`

## 3. Repo Map & Commands
- `SPEC.md`: Single source of truth for firmware, Flutter app, protocol, crypto, and hardware pinout (must be `STATUS: APPROVED` before editing source code).
- `quyet_dinh_chot_spec_v1.md`: Finalized technical decision baseline (v1.0).
- `docs/architecture.md`: System & 4-layer module architecture specification.
- `problem/problem.md` & `problem/problem_12_12_2026.md`: Resolved design contradictions and active sprint implementation risks/edge cases.
- `GEMINI.md`: Project execution rules & workflow discipline (`E -> P -> C -> C`).
- `archinve/`: Original design reports, GATT/Feistel/API PDFs, and 17 reference papers.
- **Test & Lint (Python Reference & Attack Suite):** `pytest tests/ -v`, `black --check src/ tests/`, `flake8 src/ tests/`

## 4. Team & 14-Day Roadmap
- **Member 1 (Hardware & ESP-IDF Drivers):** Verified ESP32-WROOM-32 pinout, Formex door model, isolated Servo power + MOSFET cut, HAL drivers on unified `driver/i2c_master.h` (SSD1306 OLED, DS3231 RTC + `OSF`), 4×4 Keypad + `EXT1`, Reed Switch (`50ms` debounce), Buzzer/LED, calibrated `ADC1`.
- **Member 2 (Flutter Owner App & BLE Client):** Flutter app (`flutter_blue_plus`, `pointycastle`, `flutter_secure_storage`), Provisioning/Bonding UI, Offline 30-bit Feistel PIN generator, paginated BLE log sync + hash-chain verification, guest identity mapping & alerts.
- **Member 3 (Lock FSM & NVS Storage):** Main FSM (`SLEEP`, `INPUT`, `VERIFY`, `UNLOCK`, `LOCKOUT`, `SETUP_PROVISION`, `BLE_SYNC`), 6d/9d routing, progressive `60s -> 300s` lockout, NVS sets (`W`/`U`/`B`), 200-entry circular hash-chained log + `anchor_chain_hash`, 5s Auto-Relock, 3-step `RTC_TAMPER` enforcement.
- **Member 4 (Security, Crypto & Attack Testing):** `sl_crypto` & `sl_offline_pin` C modules (mbedTLS), BLE binary protocol framing, Python 3.11+ Reference Crypto Engine + JSON Test Vectors, and 4 attack test scenarios (`NFR-06`).

## 5. Known Risks & Mitigations
- **BLE Bonding/Unpair Quirks (`flutter_blue_plus` + NimBLE):** Spike Passkey Bonding + `CMD_UNPAIR` on the demo Android device on Day 1–2; see `problem/problem_12_12_2026.md`.
- **ESP32 Hardware Traps (`ADC2`/BLE, `EXT1` wakeup, Strapping pins):** Enforced via verified GPIO pinout table in `SPEC.md` (`ADC1` only for battery, non-strapping pins for keypad).
- **BLE Replay / Tampering (`FR-11`):** Mitigated by OS Bonding (`LE SC` + `ENC_MITM`) + single-use 16B `Nonce` (`< 10s`), `AES-128-CBC`, and constant-time `HMAC-SHA256`.
- **Brute Force (`FR-12`):** Mitigated by progressive lockout (`60s -> 300s` after 5 consecutive failures) + buzzer alarm.
- **RTC Tampering (`FR-14`):** Mitigated by I2C check + DS3231 `OSF` flag + NVS monotonic watermark (`last_valid_utc`); blocks temporary codes & Phase 2 until authenticated `CMD_SYNC_TIME`.
- **Audit Log Tampering (`FR-13`):** Mitigated by 20B `SHA-256` hash-chained logs + `anchor_chain_hash[8B]` verified on Flutter App during BLE sync.
- **Servo MG996R Voltage Drop (`FR-02`):** Isolated 5V/3A Servo rail + `>= 1000 µF` bulk capacitor + MOSFET power cut (0 mA holding current).
