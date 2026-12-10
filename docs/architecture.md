# System Architecture: Offline Smart Lock (Smart_lock)
STATUS: DRAFT
UPDATED_DATE: 2026-12-05

## 1. System Overview & Architectural Boundaries
- **Goal:** Build an offline-first, one-way smart door lock for short-term rentals (modeled after `igloohome`), supporting remote time-based/one-time PIN generation without Wi-Fi on the lock, and secure BLE synchronization.
- **Modularity (`NFR-06`):** Strictly separated into 4 layers to enable parallel development by 4 members:
  1. **Hardware Abstraction Layer (HAL) [Member 1]:** Clean wrappers for Keypad, Display, Buzzer/LED, Bolt Motor, RTC (returns Unix Timestamp UTC+0), Non-volatile Memory, BLE Module, Battery ADC, and Door Sensor.
  2. **Security & Crypto Layer [Member 4]:** `TOTP` verification, `AES-128` + `HMAC-SHA256` + `Nonce` BLE packet handling, Salted `SHA-256` Master PIN, Hash-chained Audit Log, and RTC Tamper Detection.
  3. **Core FSM & Storage Layer [Member 3]:** Main state machine (`SLEEP`, `INPUT`, `VERIFY`, `UNLOCK`, `LOCKOUT`, `BLE_SYNC`), Decoy PIN stripping, 5-attempt lockout, Blocklist management (`>= 32` entries), Circular Audit Log (`100–200` entries), and Auto-Relock.
  4. **Host Application & BLE Client [Member 2]:** Initial BLE pairing (Master Seed + BLE Key + RTC Sync), offline TOTP generation (One-time & Time-window), BLE sync trigger, and Identity-mapped Audit Log + Alert Dashboard.

## 2. Core Data Flows
### A. Initial Pairing (`FR-06`)
1. Host App connects to Lock via BLE.
2. Establishes shared `Master Seed` and `BLE Encryption/Auth Key`.
3. Synchronizes `UTC+0` Unix Timestamp to Lock RTC.

### B. Offline PIN Generation & Verification (`FR-07`, `FR-08`, `FR-12`)
1. **Host:** Generates One-Time or Time-Window PIN using `TOTP(Master Seed, UTC+0 Window)`. Stores `short_hash(PIN) -> Guest Name` locally.
2. **Lock:** User wakes MCU via keypad, enters `[0..8 Decoy Digits] + [PIN] + [Confirm]`.
3. **Lock:** Strips decoy digits, checks Lockout state, verifies against `Salted SHA-256(Master PIN)` or `TOTP(Master Seed, RTC)`, and checks Blocklist.
4. **Lock:** If valid -> actuates bolt (`< 1.0s`), adds one-time PIN to Blocklist, appends hash-chained event to Circular Log. If invalid (5x) -> triggers 30–60s Lockout + buzzer.

### C. Secure BLE Sync & Audit (`FR-09`, `FR-10`, `FR-11`, `FR-13`)
1. Lock generates single-use `Nonce`.
2. Host sends encrypted/authenticated command (`AES-128` + `HMAC-SHA256` + `Nonce`) to sync RTC and push revoked PINs.
3. Lock verifies HMAC & Nonce, updates RTC/Blocklist, and returns new Circular Log entries + Battery %.
4. Host verifies log hash-chain integrity, maps `short_hash(PIN)` to Guest Name, and raises alerts for tampering, lockouts, or low battery.

## 3. Security & Tamper Controls
- **BLE Channel (`FR-11`):** `Nonce` anti-replay + `AES-128` confidentiality + `HMAC-SHA256` integrity.
- **Keypad (`FR-12`):** Max 8-digit Decoy PIN prefix; 5-strike lockout (30–60s) with buzzer.
- **Storage (`FR-13`):** No plaintext Master PIN (`SHA-256 + Salt`); secrets stored in MCU internal memory; hash-chained logs.
- **RTC (`FR-14`):** Checks oscillator power-loss flag and monotonic time; invalidates all temporary codes if tampered.

## 4. Technical Constraints & Acceptance Criteria
- [ ] `TOTP` output matches 100% between Host App and Lock Firmware against Member 4's test vectors (`NFR-04`).
- [ ] Unlock latency `< 1.0s`; BLE sync of 50 log entries `< 5.0s` (`NFR-01`).
- [ ] System operates 100% offline without Internet/BLE for all door-access & logging features (`NFR-02`).
- [ ] Passes all 4 attack test scenarios: BLE replay, 5x brute-force, log memory tampering, and RTC battery removal (`NFR-06`).
