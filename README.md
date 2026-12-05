# Project: Offline Smart Lock for Short-Term Rentals (Smart_lock)
- **Mode:** CV_ENGINEERING | **Security Level:** RED
- **Domain & Signal (`Who`):** Embedded IoT & Security / Offline-First Smart Lock (BLE + Keypad + TOTP)
- **Environment & Device (`When/Where`):** Embedded MCU (Firmware) + Host App/Web (Python 3.11+ / BLE), 2-Week Sprint (14 Days)

## 1. Problem Statement & Target SLA
- **Problem:** Short-term rental hosts (homestays, serviced apartments) face high manual key-handover costs, key loss/duplication risks, and unstable Wi-Fi at room doors.
- **Reference Product:** `igloohome` (Deadbolt 2S / Mortise 2) — offline-first, BLE-managed, time-based PINs.
- **Input:**
  - Keypad: Numeric PIN (`0-9`, Clear, Confirm) with up to 8-digit Decoy PIN prefix.
  - BLE: Encrypted/authenticated management & sync packets (`AES-128` + `HMAC-SHA256` + `Nonce`).
- **Output:**
  - Lock actuator state (Unlock / Lock / Auto-Relock), Buzzer/LED feedback, Display status, and Non-volatile Audit Log.
  - Host UI: Decrypted audit logs mapped to guest identities, battery level, and security alerts.
- **Performance Budget (NFRs):**
  - Unlock response latency: `< 1.0s` from Confirm key press to bolt actuation (`NFR-01`).
  - BLE sync latency: `< 5.0s` for a batch of 50 audit log entries (`NFR-01`).
  - Storage: `100–200` circular audit log entries; `>= 32` active blocklist/revoked codes (`NFR-03`).
  - Algorithm parity: `100%` exact TOTP match between Host UI and Lock Firmware (`NFR-04`).

## 2. Logic Flow
### Offline Access & Verification Flow
`[Keypad Input (Decoy + PIN)]` -> `[Strip <=8 Decoy Digits]` -> `[TOTP / Master Hash Check]` -> `[Blocklist & Lockout Check]` -> `[Actuate Bolt + Log Event]`

### BLE Management & Sync Flow
`[Host App]` <-> `[BLE Handshake (Nonce)]` <-> `[AES-128 + HMAC-SHA256]` <-> `[Sync RTC, Revoke Codes, Pull Hash-Chained Logs]`

## 3. Repo Map & Commands
- `Bao_cao_Dinh_huong_Thiet_ke_va_Phan_cong_Du_an_Khoa_Thong_Minh_Offline.pdf`: Design orientation, FR/NFR, and 4-member task breakdown.
- `GEMINI.md`: Project execution rules & workflow discipline (`E -> P -> C -> C`).
- `docs/architecture.txt`: System & module architecture specification.
- `SPEC.md`: Source of truth for module implementation (must be `STATUS: APPROVED` before editing source).
- **Test & Lint:** `pytest tests/ -v`, `black --check src/ tests/`, `flake8 src/ tests/`

## 4. Team & 14-Day Roadmap
- **Member 1 (Hardware & Drivers):** Circuit wiring, Formex door model, HAL wrappers (RTC -> Unix Timestamp, Display, Keypad, Bolt, Door Sensor).
- **Member 2 (Host App/Web & BLE Client):** Room/code management UI, TOTP generator, BLE sync client, identity mapping & security alerts.
- **Member 3 (Lock FSM & Integration):** Main FSM (Idle/Sleep, Input, Verify, Unlock, Lockout, Sync), blocklist, circular audit log, firmware integration.
- **Member 4 (Security & Attack Testing):** TOTP & BLE packet spec + test vectors, crypto wrappers (`AES-128`, `SHA-256`, `HMAC-SHA256`), 4 attack test scenarios.

## 5. Known Risks & Edge Cases
- **BLE Replay / Tampering:** Mitigated by per-session `Nonce`, `AES-128` encryption, and `HMAC-SHA256` authentication (`FR-11`).
- **Shoulder Surfing / Brute Force:** Mitigated by `<= 8` Decoy PIN digits and 30–60s lockout + buzzer after 5 consecutive failures (`FR-12`).
- **RTC Tampering / Battery Removal:** Mitigated by oscillator-loss flag & monotonic time check; invalidates all temporary codes (`FR-14`).
- **Log Tampering:** Mitigated by hash-chained audit logs verified on Host UI during BLE sync (`FR-13`).
- **Motor Voltage Drop / Mechanical Jam:** Isolated power/stabilization to prevent MCU brownout resets (`FR-02`).
