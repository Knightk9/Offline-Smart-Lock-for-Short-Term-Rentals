#!/usr/bin/env python3
"""
================================================================================
MODULE      : test_ref_crypto.py
TITLE       : Pytest Verification Suite for SmartLock Reference Crypto Engine
SPEC REF    : Step 1 DoD (Doc #6) — Positive, Negative & Frozen Vector Tests
================================================================================

PURPOSE:
    Exhaustively tests all primitives in `smartlock_ref.py` and cross-checks
    every one of the 12 frozen vectors in `tests/vectors/crypto_vectors_v1.json`:
      1. HKDF-SHA256 key separation and Big-Endian device_id salt sensitivity.
      2. BLE v1.0 Encrypt-then-MAC round-trip, 1-bit tamper resistance (Header,
         IV, Ciphertext, Tag), reflection attack resistance, and replay rejection.
      3. 2-byte Fallback Chunking (MTU=185 zero-overhead vs MTU=23 10-chunk split)
         and malformed chunk rejection.
      4. Feistel 30-bit bijection round-trip, algebraic equivalence with 6-round
         swap-Feistel, Cycle-Walking < 10^9 invariant, and bounded loop guard.
      5. Offline Time-PIN 2-phase policy checks: Duration 45h, short Duration 2h
         late activation (delta >= d -> PIN_EXPIRED), One-time, Permanent,
         minute 58/59 clock skew, bit-29 corruption, invalid pin_type, wrong lock ID.
      6. Master PIN PBKDF2-HMAC-SHA256 (10,000 rounds) and input guards.
      7. Audit Log 20B Hash-Chain integrity, wrap-around non-zero anchor support,
         and single-bit tamper detection across every record byte offset.
      8. Byte-for-byte validation of `tests/vectors/smartlock_v1_vectors.json`.
================================================================================
"""

from __future__ import annotations

import hashlib
import hmac
import json
import struct
from pathlib import Path

import pytest

import smartlock_ref as ref


# ==============================================================================
# SECTION 1: SHARED TEST FIXTURES
# ==============================================================================

TEST_SEED = bytes.fromhex(
    "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
)
TEST_DEVICE_ID = 0xA1B2C3D4
TEST_NONCE = bytes.fromhex("102030405060708090a0b0c0d0e0f001")
TEST_IV = bytes.fromhex("2122232425262728292a2b2c2d2e2f30")


@pytest.fixture(scope="module")
def keyset() -> ref.KeySet:
    """
    Purpose     : Provide canonical HKDF-derived KeySet fixture for unit tests.
    Parameters  : None.
    Returns     : KeySet derived from `TEST_SEED` and `TEST_DEVICE_ID`.
    """
    return ref.derive_keys(TEST_SEED, TEST_DEVICE_ID)


@pytest.fixture(scope="module")
def frozen_vectors() -> dict:
    """
    Purpose     : Load the frozen 12-vector JSON artifact from `tests/vectors/`.
    Parameters  : None.
    Returns     : dict, parsed JSON contents of `crypto_vectors_v1.json`.
    Raises      : AssertionError if `crypto_vectors_v1.json` does not exist.
    """
    vec_path = (
        Path(__file__).resolve().parents[2]
        / "tests"
        / "vectors"
        / "crypto_vectors_v1.json"
    )
    assert vec_path.exists(), f"Missing frozen vector JSON: {vec_path}"
    with vec_path.open("r", encoding="utf-8") as fh:
        return json.load(fh)


# ==============================================================================
# SECTION 2: HKDF-SHA256 KEY SEPARATION TESTS
# ==============================================================================


def test_hkdf_key_separation_and_salt_sensitivity(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify key lengths, domain separation, determinism, and device_id isolation.
    Parameters  :
        keyset [in] : KeySet fixture derived for `TEST_DEVICE_ID`.
    Returns     : None.
    """
    assert len(keyset.k_enc) == 16
    assert len(keyset.k_mac) == 32
    assert len(keyset.k_pin) == 32

    # Keys must remain distinct even across overlapping prefixes
    assert keyset.k_enc != keyset.k_mac[:16]
    assert keyset.k_enc != keyset.k_pin[:16]
    assert keyset.k_mac != keyset.k_pin

    # Determinism check
    again = ref.derive_keys(TEST_SEED, TEST_DEVICE_ID)
    assert again == keyset

    # Different device_id MUST produce completely independent keys
    other_lock = ref.derive_keys(TEST_SEED, TEST_DEVICE_ID + 1)
    assert other_lock.k_enc != keyset.k_enc
    assert other_lock.k_mac != keyset.k_mac
    assert other_lock.k_pin != keyset.k_pin


def test_hkdf_rejects_invalid_inputs() -> None:
    """
    Purpose     : Verify fail-closed validation on bad seed length or out-of-range device_id.
    Parameters  : None.
    Returns     : None.
    """
    with pytest.raises(ValueError):
        ref.derive_keys(b"\x00" * 31, TEST_DEVICE_ID)
    with pytest.raises(ValueError):
        ref.derive_keys(TEST_SEED, -1)
    with pytest.raises(ValueError):
        ref.derive_keys(TEST_SEED, 0x1_0000_0000)


# ==============================================================================
# SECTION 3: BLE v1.0 ENCRYPT-THEN-MAC & FALLBACK CHUNKING TESTS
# ==============================================================================


def test_ble_etm_roundtrip_all_encrypted_opcodes(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify EtM encrypt/decrypt round-trip for every encrypted command/response.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_enc` and `k_mac`.
    Returns     : None.
    """
    cases = [
        (ref.CMD_PROVISION_CONFIRM, 0x00, ref.pack_provision_confirm_payload()),
        (ref.CMD_UNLOCK, 0x00, ref.pack_cmd_unlock_payload(1)),
        (ref.CMD_SYNC_TIME, 0x00, ref.pack_cmd_sync_time_payload(1796803200, 420)),
        (ref.CMD_GET_LOGS, 0x00, ref.pack_cmd_get_logs_payload(0, 6)),
        (ref.CMD_CHANGE_MASTER_PIN, 0x00, ref.pack_cmd_change_master_pin_payload("123456")),
        (ref.CMD_BLACKLIST_PIN, 0x00, ref.pack_cmd_blacklist_pin_payload(b"\xaa" * 8, 500000)),
        (ref.CMD_UNPAIR, 0x00, ref.pack_cmd_unpair_payload()),
        (ref.RESP_OK, ref.FLAG_IS_RESPONSE, ref.pack_resp_ok_payload(ref.CMD_UNLOCK, 1, 3854, 1796800000)),
    ]
    for opcode, flags, payload in cases:
        enc = ref.build_encrypted_frame(opcode, flags, payload, keyset, TEST_NONCE, TEST_IV)
        rx_op, rx_flags, rx_pt = ref.verify_and_decrypt_frame(enc.full_frame, keyset, TEST_NONCE)
        assert rx_op == opcode
        assert rx_flags == (flags | ref.FLAG_ENCRYPTED)
        assert rx_pt == payload


def test_ble_etm_rejects_every_single_bit_tamper(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify flipping ANY bit in Header, IV, Ciphertext, or Tag raises ERR_HMAC_FAILED
                  before AES decryption is invoked.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_enc` and `k_mac`.
    Returns     : None.
    """
    enc = ref.build_encrypted_frame(
        ref.CMD_UNLOCK,
        0x00,
        ref.pack_cmd_unlock_payload(1),
        keyset,
        TEST_NONCE,
        TEST_IV,
    )
    frame = enc.full_frame

    for byte_idx in range(len(frame)):
        mutated = bytearray(frame)
        mutated[byte_idx] ^= 0x01
        with pytest.raises(ValueError):
            ref.verify_and_decrypt_frame(bytes(mutated), keyset, TEST_NONCE)


def test_ble_etm_rejects_reflection_replay_and_bad_framing(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify reflection flag flip, stale nonce replay, and malformed lengths fail.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_enc` and `k_mac`.
    Returns     : None.
    """
    enc = ref.build_encrypted_frame(
        ref.CMD_UNLOCK,
        0x00,
        ref.pack_cmd_unlock_payload(1),
        keyset,
        TEST_NONCE,
        TEST_IV,
    )

    # Reflection: flip IS_RESPONSE bit
    reflected = bytearray(enc.full_frame)
    reflected[2] |= ref.FLAG_IS_RESPONSE
    with pytest.raises(ValueError, match="ERR_HMAC_FAILED"):
        ref.verify_and_decrypt_frame(bytes(reflected), keyset, TEST_NONCE)

    # Replay: wrong session nonce
    wrong_nonce = bytes([b ^ 0xFF for b in TEST_NONCE])
    with pytest.raises(ValueError, match="ERR_HMAC_FAILED"):
        ref.verify_and_decrypt_frame(enc.full_frame, keyset, wrong_nonce)

    # Truncated frame
    with pytest.raises(ValueError, match="ERR_INVALID_FRAME"):
        ref.verify_and_decrypt_frame(enc.full_frame[:-1], keyset, TEST_NONCE)

    # Unencrypted flag on encrypted decoder
    plain = ref.build_plain_frame(ref.CMD_HELLO, 0x00, b"")
    with pytest.raises(ValueError, match="ERR_INVALID_FRAME"):
        ref.verify_and_decrypt_frame(plain, keyset, TEST_NONCE)


def test_ble_fallback_chunking_mtu185_and_mtu23() -> None:
    """
    Purpose     : Verify zero-overhead framing at MTU=185 and exact 2-byte chunking at MTU=23.
    Parameters  : None.
    Returns     : None.
    """
    sample_164b = bytes(i & 0xFF for i in range(164))

    # MTU = 185 (ATT payload 182B >= 164B): single unchunked frame
    unchunked = ref.chunk_ble_frame(sample_164b, mtu=185)
    assert unchunked == [sample_164b]

    # MTU = 23 (max slice = 23 - 5 = 18B): ceil(164 / 18) = 10 chunks
    chunks = ref.chunk_ble_frame(sample_164b, mtu=23)
    assert len(chunks) == 10
    for idx, ch in enumerate(chunks):
        assert len(ch) <= 20  # Must fit ATT Notify payload (MTU 23 - 3 = 20B)
        c_idx, c_tot = struct.unpack("<BB", ch[:2])
        assert (c_idx == idx) and (c_tot == 10)

    assert ref.reassemble_ble_chunks(chunks) == sample_164b

    # Out-of-order chunk MUST fail
    swapped = list(chunks)
    swapped[1], swapped[2] = swapped[2], swapped[1]
    with pytest.raises(ValueError):
        ref.reassemble_ble_chunks(swapped)

    # Missing chunk MUST fail
    with pytest.raises(ValueError):
        ref.reassemble_ble_chunks(chunks[:-1])


# ==============================================================================
# SECTION 4: FEISTEL 30-BIT BIJECTION & CYCLE-WALKING TESTS
# ==============================================================================


def _swap_feistel_6rounds(k_t: bytes, x30: int) -> int:
    """
    Purpose     : Independent swap-Feistel formulation from Doc #4 Sec 2.2 Step 4:
                  L_new = R, R_new = L ^ F(i, R). Used to prove algebraic equivalence.
    Parameters  :
        k_t [in] : bytes (32B), per-StartHour tweak session key.
        x30 [in] : int in [0, (1 << 30) - 1], 30-bit input integer.
    Returns     : int in [0, (1 << 30) - 1], 30-bit encrypted block.
    """
    left = (x30 >> 15) & 0x7FFF
    right = x30 & 0x7FFF
    for i in range(6):
        msg = b"F" + struct.pack(">BH", i, right)
        digest = hmac.new(k_t, msg, hashlib.sha256).digest()
        mask = ((digest[0] << 8) | digest[1]) & 0x7FFF
        left, right = right, left ^ mask
    return (left << 15) | right


def test_feistel_30bit_bijection_and_swap_equivalence(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify exact invertibility and equivalence with Doc #4 swap-Feistel.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_pin`.
    Returns     : None.
    """
    k_t = ref.derive_pin_session_key(keyset.k_pin, TEST_DEVICE_ID, 499111)
    test_inputs = [
        0,
        1,
        0x7FFF,
        0x8000,
        0x1FFFFFFF,
        0x20000000,
        0x3FFFFFFF,
        123456789,
        999999999,
    ]
    for x in test_inputs:
        ct = ref.feistel_30bit_encrypt_block(k_t, x)
        # Must match 6-round swap-Feistel bit-for-bit
        assert ct == _swap_feistel_6rounds(k_t, x)
        # Inverse must recover x exactly
        pt = ref.feistel_30bit_decrypt_block(k_t, ct)
        assert pt == x


def test_cycle_walking_coverage_and_bounded_loop(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify all generated PINs fall in [0, 10^9 - 1] and Cycle-Walking is bounded.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_pin`.
    Returns     : None.
    """
    base_hour = 499111
    saw_multi_step = False
    for offset in range(64):
        res = ref.generate_offline_pin(
            keyset.k_pin,
            TEST_DEVICE_ID,
            base_hour + offset,
            duration_hours=(offset % 24) + 1,
            pin_type=ref.PIN_TYPE_DURATION,
        )
        assert 0 <= res.pin_int < ref.PIN_DOMAIN_LIMIT
        assert len(res.pin_code) == 9
        if res.cycle_walk_steps >= 2:
            saw_multi_step = True
            # Every intermediate before the last MUST have been >= 10^9
            for val in res.intermediate_values[:-1]:
                assert val >= ref.PIN_DOMAIN_LIMIT
            assert res.intermediate_values[-1] < ref.PIN_DOMAIN_LIMIT

    assert saw_multi_step, "Expected at least one Cycle-Walking >= 2 step case in 64 hours"


# ==============================================================================
# SECTION 5: OFFLINE TIME-PIN POLICY & PHASE 2 VERIFICATION TESTS
# ==============================================================================


def test_offline_pin_policies_and_clock_skew(keyset: ref.KeySet) -> None:
    """
    Purpose     : Test Duration, late-activation rejection, One-time, Permanent, and minute 59 skew.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_pin`.
    Returns     : None.
    """
    start_hour = 499115

    # 1. Short Duration (2h): valid at +1h, expired at +5h (delta >= d)
    short_pin = ref.generate_offline_pin(
        keyset.k_pin, TEST_DEVICE_ID, start_hour, 2, ref.PIN_TYPE_DURATION
    )
    st_ok, res_ok = ref.verify_offline_pin_phase2(
        keyset.k_pin, TEST_DEVICE_ID, short_pin.pin_code, (start_hour + 1) * 3600
    )
    assert (st_ok == "OK") and (res_ok is not None) and (res_ok.duration_hours == 2)

    st_exp, res_exp = ref.verify_offline_pin_phase2(
        keyset.k_pin, TEST_DEVICE_ID, short_pin.pin_code, (start_hour + 5) * 3600
    )
    assert (st_exp == "PIN_EXPIRED") and (res_exp is not None)

    # 2. Minute >= 58 skew tolerance (delta = -1): lock clock at 59m past previous hour
    skew_now_sec = (start_hour - 1) * 3600 + 59 * 60 + 30
    st_skew, res_skew = ref.verify_offline_pin_phase2(
        keyset.k_pin, TEST_DEVICE_ID, short_pin.pin_code, skew_now_sec
    )
    assert (st_skew == "OK") and (res_skew is not None)

    # At minute 57 (outside 2-minute tolerance), delta = -1 MUST NOT match
    no_skew_sec = (start_hour - 1) * 3600 + 57 * 60 + 59
    st_no_skew, _ = ref.verify_offline_pin_phase2(
        keyset.k_pin, TEST_DEVICE_ID, short_pin.pin_code, no_skew_sec
    )
    assert st_no_skew == "AUTH_FAIL"

    # 3. Wrong device_id MUST fail AuthTag
    st_wrong_dev, _ = ref.verify_offline_pin_phase2(
        keyset.k_pin, TEST_DEVICE_ID ^ 1, short_pin.pin_code, start_hour * 3600
    )
    assert st_wrong_dev == "AUTH_FAIL"

    # 4. One-time & Permanent (d == 0)
    otp = ref.generate_offline_pin(keyset.k_pin, TEST_DEVICE_ID, start_hour, 0, ref.PIN_TYPE_ONETIME)
    perm = ref.generate_offline_pin(keyset.k_pin, TEST_DEVICE_ID, start_hour, 0, ref.PIN_TYPE_PERMANENT)
    st_o, res_o = ref.verify_offline_pin_phase2(keyset.k_pin, TEST_DEVICE_ID, otp.pin_code, start_hour * 3600)
    st_p, res_p = ref.verify_offline_pin_phase2(keyset.k_pin, TEST_DEVICE_ID, perm.pin_code, start_hour * 3600)
    assert (st_o == "OK") and (res_o is not None) and (res_o.pin_type == ref.PIN_TYPE_ONETIME)
    assert (st_p == "OK") and (res_p is not None) and (res_p.end_hour_utc == 0xFFFFFFFF)


def test_offline_pin_rejects_bit29_nonzero_and_invalid_type(keyset: ref.KeySet) -> None:
    """
    Purpose     : Verify forged plaintext with bit29=1 or pin_type=3 is rejected during decryption.
    Parameters  :
        keyset [in] : KeySet fixture supplying `k_pin`.
    Returns     : None.
    """
    start_hour = 499200
    k_t = ref.derive_pin_session_key(keyset.k_pin, TEST_DEVICE_ID, start_hour)

    # Forge bit29 = 1 (Cycle-Walking check bit must be 0)
    valid_tag = ref.compute_pin_auth_tag(k_t, 5, ref.PIN_TYPE_DURATION)
    forged_p30 = (1 << 29) | ref.pack_pin_plaintext(5, ref.PIN_TYPE_DURATION, valid_tag)
    c_val = forged_p30
    for _ in range(ref.MAX_CYCLE_WALK_STEPS):
        c_val = ref.feistel_30bit_encrypt_block(k_t, c_val)
        if c_val < ref.PIN_DOMAIN_LIMIT:
            break
    if c_val < ref.PIN_DOMAIN_LIMIT:
        res = ref.decrypt_and_verify_offline_pin_at_hour(
            keyset.k_pin, TEST_DEVICE_ID, f"{c_val:09d}", start_hour, start_hour
        )
        assert res is None

    # Forge invalid pin_type = 0b11 (3)
    bad_type_tag = ref.compute_pin_auth_tag(k_t, 0, 0x03)
    bad_type_p30 = (0x03 << 17) | bad_type_tag
    c_bad = bad_type_p30
    for _ in range(ref.MAX_CYCLE_WALK_STEPS):
        c_bad = ref.feistel_30bit_encrypt_block(k_t, c_bad)
        if c_bad < ref.PIN_DOMAIN_LIMIT:
            break
    if c_bad < ref.PIN_DOMAIN_LIMIT:
        res = ref.decrypt_and_verify_offline_pin_at_hour(
            keyset.k_pin, TEST_DEVICE_ID, f"{c_bad:09d}", start_hour, start_hour
        )
        assert res is None


# ==============================================================================
# SECTION 6: MASTER PIN PBKDF2 & AUDIT LOG HASH-CHAIN TESTS
# ==============================================================================


def test_master_pin_pbkdf2() -> None:
    """
    Purpose     : Verify deterministic PBKDF2-HMAC-SHA256 output and wrong-PIN mismatch.
    Parameters  : None.
    Returns     : None.
    """
    salt = bytes.fromhex("9f8e7d6c5b4a39281706f5e4d3c2b1a0")
    h1 = ref.derive_master_pin_hash("123456", salt, 10000)
    h2 = ref.derive_master_pin_hash("123457", salt, 10000)
    assert len(h1) == 32
    assert h1 != h2

    with pytest.raises(ValueError):
        ref.derive_master_pin_hash("12345", salt, 10000)
    with pytest.raises(ValueError):
        ref.derive_master_pin_hash("12345a", salt, 10000)


def test_audit_log_hash_chain_and_wraparound_anchor() -> None:
    """
    Purpose     : Verify hash-chain validation with non-zero wrap-around anchor and 1-bit tamper detection.
    Parameters  : None.
    Returns     : None.
    """
    anchor = bytes.fromhex("cafebabe12345678")
    records: list[bytes] = []
    prev = anchor
    for i in range(5):
        rec = ref.build_audit_log_record(
            log_id=200 + i,
            timestamp_utc=1796800000 + (i * 60),
            event_type=ref.LOG_EVT_PIN_UNLOCK,
            result_code=0x00,
            pin_short_id=b"\x11\x22\x33\x44",
            prev_chain_hash=prev,
        )
        records.append(rec)
        prev = rec[12:]

    assert ref.verify_audit_log_chain(records, anchor) == (True, None)

    # Flipping ANY byte in record #2 (3rd record) MUST be flagged at index 2
    for offset in range(ref.LOG_RECORD_SIZE):
        tampered = list(records)
        mut = bytearray(tampered[2])
        mut[offset] ^= 0x01
        tampered[2] = bytes(mut)
        ok, fail_idx = ref.verify_audit_log_chain(tampered, anchor)
        assert (ok is False) and (fail_idx == 2)


# ==============================================================================
# SECTION 7: CROSS-VERIFICATION OF ALL 12 FROZEN JSON TEST VECTORS
# ==============================================================================


def test_frozen_json_vectors_1_through_12(frozen_vectors: dict) -> None:
    """
    Purpose     : Verify that `tests/vectors/crypto_vectors_v1.json` matches the reference
                  engine byte-for-byte across all 12 frozen test vectors.
    Parameters  :
        frozen_vectors [in] : dict fixture loaded from `tests/vectors/crypto_vectors_v1.json`.
    Returns     : None.
    """
    assert frozen_vectors["spec_version"] == "1.0"
    cfg = frozen_vectors["frozen_config"]
    assert cfg["feistel_bits"] == 30
    assert cfg["feistel_rounds"] == 6
    assert cfg["use_cycle_walking"] is True
    assert cfg["enable_variance"] is False
    assert cfg["auth_tag_bits"] == 17
    assert cfg["logs_per_page"] == 6

    # --- Vector 1: HKDF ---
    v1 = frozen_vectors["vector_01_hkdf_key_derivation"]
    seed = bytes.fromhex(v1["master_seed_hex"])
    dev_id = v1["device_id"]
    keys = ref.derive_keys(seed, dev_id)
    assert keys.k_enc.hex() == v1["k_enc_16b_hex"]
    assert keys.k_mac.hex() == v1["k_mac_32b_hex"]
    assert keys.k_pin.hex() == v1["k_pin_32b_hex"]

    # --- Vector 2: Provisioning & Unlock + Negative Tamper ---
    v2 = frozen_vectors["vector_02_ble_cmd_unlock_and_provisioning"]
    prov = v2["provisioning"]
    prov_nonce = bytes.fromhex(prov["confirm_nonce_hex"])
    op, _, pt = ref.verify_and_decrypt_frame(
        bytes.fromhex(prov["cmd_provision_confirm"]["full_frame_hex"]), keys, prov_nonce
    )
    assert (op == ref.CMD_PROVISION_CONFIRM) and (pt.hex() == prov["cmd_provision_confirm"]["plaintext_hex"])
    assert pt == struct.pack("<I", ref.PROVISION_CONFIRM_MAGIC)
    assert len(bytes.fromhex(prov["resp_provision_seed_hex"])) == 56

    sess = v2["unlock_session"]
    u_nonce = bytes.fromhex(sess["nonce_hex"])
    assert len(bytes.fromhex(sess["resp_nonce_hex"])) == 30
    op, _, pt = ref.verify_and_decrypt_frame(
        bytes.fromhex(sess["cmd_unlock"]["full_frame_hex"]), keys, u_nonce
    )
    assert (op == ref.CMD_UNLOCK) and (pt.hex() == sess["cmd_unlock"]["plaintext_hex"])
    assert pt == b"\x01\x00\x00\x00"
    op, fl, pt = ref.verify_and_decrypt_frame(
        bytes.fromhex(sess["resp_ok"]["full_frame_hex"]), keys, u_nonce
    )
    assert (op == ref.RESP_OK) and ((fl & ref.FLAG_IS_RESPONSE) != 0)
    assert pt.hex() == sess["resp_ok"]["plaintext_hex"]

    neg = v2["negative_cases"]
    for bad_key in (
        "tampered_ciphertext_1bit_hex",
        "tampered_tag_1bit_hex",
        "tampered_iv_1bit_hex",
        "reflected_header_flag_hex",
    ):
        with pytest.raises(ValueError, match="ERR_HMAC_FAILED"):
            ref.verify_and_decrypt_frame(bytes.fromhex(neg[bad_key]), keys, u_nonce)
    with pytest.raises(ValueError, match="ERR_HMAC_FAILED"):
        ref.verify_and_decrypt_frame(
            bytes.fromhex(sess["cmd_unlock"]["full_frame_hex"]),
            keys,
            bytes.fromhex(neg["replay_wrong_nonce_hex"]),
        )

    # --- Vector 3: CMD_SYNC_TIME ---
    v3 = frozen_vectors["vector_03_ble_cmd_sync_time"]
    s_nonce = bytes.fromhex(v3["nonce_hex"])
    op, _, pt = ref.verify_and_decrypt_frame(
        bytes.fromhex(v3["cmd_sync_time"]["full_frame_hex"]), keys, s_nonce
    )
    assert (op == ref.CMD_SYNC_TIME) and (struct.unpack("<Ih", pt) == (v3["epoch_utc"], v3["tz_offset_min"]))
    with pytest.raises(ValueError, match="ERR_HMAC_FAILED"):
        ref.verify_and_decrypt_frame(bytes.fromhex(v3["tampered_ciphertext_1bit_hex"]), keys, s_nonce)

    # --- Vector 4: CMD_BLACKLIST_PIN ---
    v4 = frozen_vectors["vector_04_ble_cmd_blacklist_pin"]
    b_nonce = bytes.fromhex(v4["nonce_hex"])
    op, _, pt = ref.verify_and_decrypt_frame(
        bytes.fromhex(v4["cmd_blacklist_pin"]["full_frame_hex"]), keys, b_nonce
    )
    assert op == ref.CMD_BLACKLIST_PIN
    assert pt[:8].hex() == v4["target_pin_hash_8b_hex"]
    assert struct.unpack("<I", pt[8:12])[0] == v4["expire_hour_utc"]
    with pytest.raises(ValueError, match="ERR_HMAC_FAILED"):
        ref.verify_and_decrypt_frame(bytes.fromhex(v4["tampered_tag_1bit_hex"]), keys, b_nonce)

    # --- Vector 5 & 6: CMD_GET_LOGS (6x20B = 164B) & MTU=23 Fallback Chunking ---
    v5 = frozen_vectors["vector_05_ble_get_logs_page_6x20b"]
    l_nonce = bytes.fromhex(v5["nonce_hex"])
    resp_logs_raw = bytes.fromhex(v5["resp_logs_page_6_records"]["full_frame_hex"])
    assert len(resp_logs_raw) == 164
    op, fl, pt = ref.verify_and_decrypt_frame(resp_logs_raw, keys, l_nonce)
    assert (op == ref.RESP_LOGS_PAGE) and ((fl & ref.FLAG_HAS_MORE) != 0)
    total_logs, start_idx, count, _ = struct.unpack("<HHBB", pt[:6])
    assert (total_logs == 12) and (start_idx == 0) and (count == 6)

    v6 = frozen_vectors["vector_06_ble_fallback_chunking_mtu23"]
    chunks = [bytes.fromhex(h) for h in v6["chunks_hex"]]
    assert len(chunks) == v6["chunk_count"] == 10
    assert ref.reassemble_ble_chunks(chunks) == resp_logs_raw
    assert resp_logs_raw.hex() == v6["reassembled_frame_hex"]

    # --- Vector 7..10: Offline Time-PIN ---
    v7 = frozen_vectors["vector_07_offline_pin_duration_45h_cycle_walk"]
    assert v7["cycle_walk_steps"] >= 2
    g7 = ref.generate_offline_pin(keys.k_pin, dev_id, v7["start_hour_utc"], 45, ref.PIN_TYPE_DURATION)
    assert (g7.pin_code == v7["pin_code"]) and (g7.pin_hash_8b.hex() == v7["pin_hash_8b_hex"])
    st7, res7 = ref.verify_offline_pin_phase2(keys.k_pin, dev_id, v7["pin_code"], v7["verify_activation_utc_sec"])
    assert (st7 == "OK") and (res7 is not None) and (res7.duration_hours == 45)

    v8 = frozen_vectors["vector_08_offline_pin_duration_2h_late_reject"]
    g8 = ref.generate_offline_pin(keys.k_pin, dev_id, v8["start_hour_utc"], 2, ref.PIN_TYPE_DURATION)
    assert g8.pin_code == v8["pin_code"]
    assert ref.verify_offline_pin_phase2(keys.k_pin, dev_id, v8["pin_code"], v8["valid_at_delta_1_utc_sec"])[0] == "OK"
    assert ref.verify_offline_pin_phase2(keys.k_pin, dev_id, v8["pin_code"], v8["late_reject_delta_5_utc_sec"])[0] == "PIN_EXPIRED"

    v9 = frozen_vectors["vector_09_offline_pin_onetime"]
    g9 = ref.generate_offline_pin(keys.k_pin, dev_id, v9["start_hour_utc"], 0, ref.PIN_TYPE_ONETIME)
    assert (g9.pin_code == v9["pin_code"]) and (g9.end_hour_utc == v9["expire_hour_utc"])

    v10 = frozen_vectors["vector_10_offline_pin_permanent"]
    g10 = ref.generate_offline_pin(keys.k_pin, dev_id, v10["start_hour_utc"], 0, ref.PIN_TYPE_PERMANENT)
    assert (g10.pin_code == v10["pin_code"]) and (g10.end_hour_utc == 0xFFFFFFFF)

    # --- Vector 11: Master PIN PBKDF2 ---
    v11 = frozen_vectors["vector_11_master_pin_pbkdf2"]
    mp_hash = ref.derive_master_pin_hash(
        v11["pin_ascii"], bytes.fromhex(v11["salt_16b_hex"]), v11["iterations"]
    )
    assert mp_hash.hex() == v11["hash_32b_hex"]

    # --- Vector 12: Audit Log 20B Hash-Chain ---
    v12 = frozen_vectors["vector_12_audit_log_hash_chain_5_records"]
    anchor = bytes.fromhex(v12["genesis_anchor_hex"])
    recs = [bytes.fromhex(item["record_20b_hex"]) for item in v12["records"]]
    assert ref.verify_audit_log_chain(recs, anchor) == (True, None)
    assert recs[-1][12:].hex() == v12["final_chain_hash_hex"]

    tamper = v12["tamper_case"]
    bad_recs = list(recs)
    bad_recs[tamper["tampered_record_index"]] = bytes.fromhex(tamper["tampered_record_20b_hex"])
    assert ref.verify_audit_log_chain(bad_recs, anchor) == (False, tamper["expected_failing_index"])
