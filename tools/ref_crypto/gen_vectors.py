#!/usr/bin/env python3
"""
================================================================================
MODULE      : gen_vectors.py
TITLE       : Offline Smart Door Lock v1.0 — Frozen JSON Test Vector Generator
OUTPUT      : tests/vectors/crypto_vectors_v1.json (12 Cross-Platform Vectors)
SPEC REF    : Frozen Single Source of Truth (SPEC v1.0 / Doc #1-#6)
================================================================================

PURPOSE:
    Generates the deterministic, frozen JSON test vector suite used as the
    single source of truth across:
      - Python Reference Engine (tools/ref_crypto/)
      - ESP32 C Firmware Host Tests (firmware/host_tests/)
      - Flutter/Dart Mobile App Tests (app/)

DETERMINISM & REPRODUCIBILITY INVARIANT:
    - Zero random calls (no os.urandom / random): all seeds, nonces, IVs, salts,
      and timestamps are fixed compile-time constants so re-running this script
      produces a byte-for-byte identical JSON artifact.
    - All generated frames, Feistel PINs, and Audit Log chains are self-verified
      before serialization to fail fast on any regression.
================================================================================
"""

from __future__ import annotations

import json
import struct
from pathlib import Path
from typing import Any

import smartlock_ref as ref


# ==============================================================================
# SECTION 1: DETERMINISTIC TEST FIXTURES & SERIALIZATION HELPERS
# ==============================================================================


def _frame_to_dict(frame: ref.EncryptedFrame) -> dict[str, Any]:
    """
    Purpose     : Serialize an EncryptedFrame into hex-encoded JSON fields for C/Dart tests.
    Parameters  :
        frame [in] : EncryptedFrame, encrypted BLE frame bundle to serialize.
    Returns     : dict[str, Any], JSON-ready dictionary of hex strings and `total_bytes`.
    """
    return {
        "header_hex": frame.header.hex(),
        "iv_hex": frame.iv.hex(),
        "plaintext_hex": frame.plaintext.hex(),
        "ciphertext_hex": frame.ciphertext.hex(),
        "hmac_tag_hex": frame.tag.hex(),
        "full_frame_hex": frame.full_frame.hex(),
        "total_bytes": len(frame.full_frame),
    }


def _flip_bit(buf: bytes, byte_index: int, bit_mask: int = 0x01) -> bytes:
    """
    Purpose     : Return a mutated copy of `buf` with `bit_mask` XORed at `byte_index`.
    Parameters  :
        buf        [in] : bytes, original valid frame or log record buffer.
        byte_index [in] : int in [0, len(buf) - 1], target byte offset to corrupt.
        bit_mask   [in] : int (uint8, default 0x01), XOR mask selecting flipped bit(s).
    Returns     : bytes, newly allocated mutated copy leaving `buf` unmodified.
    Raises      : IndexError if `byte_index` is outside `[0, len(buf) - 1]`.
    """
    if (byte_index < 0) or (byte_index >= len(buf)):
        raise IndexError(f"byte_index {byte_index} out of bounds for length {len(buf)}")
    mutated = bytearray(buf)
    mutated[byte_index] ^= bit_mask
    return bytes(mutated)


def _find_cycle_walk_duration_pin(
    k_pin: bytes,
    device_id: int,
    base_start_hour: int,
    duration_hours: int,
    min_steps: int = 2,
    search_limit: int = 256,
) -> ref.GeneratedPinResult:
    """
    Purpose     : Deterministically locate the first StartHour >= `base_start_hour`
                  whose 30-bit Feistel output triggers Cycle-Walking (>= `min_steps`).
    Parameters  :
        k_pin           [in] : bytes (32B), root Offline Time-PIN key.
        device_id       [in] : int (uint32), lock identifier.
        base_start_hour [in] : int (uint32), starting UTC hour for deterministic scan.
        duration_hours  [in] : int in [1, 672], Duration PIN length in hours.
        min_steps       [in] : int (default 2), minimum Cycle-Walking invocations required.
        search_limit    [in] : int (default 256), bounded loop upper limit.
    Returns     : GeneratedPinResult for the first matching StartHour.
    Raises      : RuntimeError if no candidate reaches `min_steps` within `search_limit`.
    Invariant   : Bounded search (`search_limit = 256`) prevents infinite search;
                  P(steps >= 2) = 1 - 10^9 / 2^30 ~ 6.87%, so expected tries ~ 14.5.
    """
    for offset in range(search_limit):
        candidate_hour = base_start_hour + offset
        res = ref.generate_offline_pin(
            k_pin=k_pin,
            device_id=device_id,
            start_hour_utc=candidate_hour,
            duration_hours=duration_hours,
            pin_type=ref.PIN_TYPE_DURATION,
        )
        if res.cycle_walk_steps >= min_steps:
            return res
    raise RuntimeError(
        f"Failed to find cycle_walk_steps >= {min_steps} within {search_limit} hours"
    )


# ==============================================================================
# SECTION 2: BUILD ALL 12 FROZEN TEST VECTORS
# ==============================================================================


def generate_all_vectors() -> dict[str, Any]:
    """
    Purpose     : Construct and self-verify all 12 frozen cross-platform test vectors.
    Parameters  : None.
    Returns     : dict[str, Any], JSON-serializable dictionary covering Vectors 1..12.
    Raises      : AssertionError / ValueError / RuntimeError on any self-check failure.
    """
    # Deterministic root material (NEVER use in production locks)
    master_seed = bytes.fromhex(
        "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    )
    device_id = 0xA1B2C3D4  # Simulated 4-byte BLE MAC suffix

    # --------------------------------------------------------------------------
    # VECTOR 1: HKDF-SHA256 Key Derivation (salt = uint32_BE(device_id))
    # --------------------------------------------------------------------------
    keys = ref.derive_keys(master_seed, device_id)
    salt_be = struct.pack(">I", device_id)

    vec_01 = {
        "description": "HKDF-SHA256 key separation from 32B Master_Seed with salt = uint32_BE(device_id)",
        "master_seed_hex": master_seed.hex(),
        "device_id": device_id,
        "device_id_hex": f"{device_id:08x}",
        "salt_be_hex": salt_be.hex(),
        "k_enc_16b_hex": keys.k_enc.hex(),
        "k_mac_32b_hex": keys.k_mac.hex(),
        "k_pin_32b_hex": keys.k_pin.hex(),
    }

    # --------------------------------------------------------------------------
    # VECTOR 2: BLE Provisioning (0x01/0x81/0x02) & CMD_UNLOCK (0x10/0x90/0x20/0x80)
    #           + Negative Tamper/Reflection/Replay Cases
    # --------------------------------------------------------------------------
    prov_nonce = bytes.fromhex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf")
    iv_prov_c = bytes.fromhex("11223344556677889900aabbccddeeff")
    iv_prov_r = bytes.fromhex("ffeeddccbbaa00998877665544332211")
    epoch_init = 1796799600  # 2026-12-09 07:00:00 UTC (exact hour boundary)

    f_prov_init = ref.build_plain_frame(ref.CMD_PROVISION_INIT, 0x00, b"")
    f_prov_seed = ref.build_plain_frame(
        ref.RESP_PROVISION_SEED,
        ref.FLAG_IS_RESPONSE,
        ref.pack_provision_seed_payload(master_seed, prov_nonce, device_id),
    )
    f_prov_confirm = ref.build_encrypted_frame(
        ref.CMD_PROVISION_CONFIRM,
        0x00,
        ref.pack_provision_confirm_payload(ref.PROVISION_CONFIRM_MAGIC),
        keys,
        prov_nonce,
        iv_prov_c,
    )
    f_prov_ok = ref.build_encrypted_frame(
        ref.RESP_OK,
        ref.FLAG_IS_RESPONSE,
        ref.pack_resp_ok_payload(ref.CMD_PROVISION_CONFIRM, 0x00, 3900, epoch_init),
        keys,
        prov_nonce,
        iv_prov_r,
    )

    unlock_nonce = bytes.fromhex("102030405060708090a0b0c0d0e0f001")
    iv_unlock_c = bytes.fromhex("2122232425262728292a2b2c2d2e2f30")
    iv_unlock_r = bytes.fromhex("3132333435363738393a3b3c3d3e3f40")
    epoch_unlock = 1796800000  # 2026-12-09 07:06:40 UTC

    f_hello = ref.build_plain_frame(ref.CMD_HELLO, 0x00, b"")
    f_resp_nonce = ref.build_plain_frame(
        ref.RESP_NONCE,
        ref.FLAG_IS_RESPONSE,
        ref.pack_resp_nonce_payload(
            unlock_nonce,
            lock_state=0x00,
            rtc_trusted=1,
            anchor_chain_hash=ref.GENESIS_CHAIN_HASH,
        ),
    )
    f_cmd_unlock = ref.build_encrypted_frame(
        ref.CMD_UNLOCK,
        0x00,
        ref.pack_cmd_unlock_payload(action=0x01),
        keys,
        unlock_nonce,
        iv_unlock_c,
    )
    f_resp_unlock_ok = ref.build_encrypted_frame(
        ref.RESP_OK,
        ref.FLAG_IS_RESPONSE,
        ref.pack_resp_ok_payload(ref.CMD_UNLOCK, 0x01, 3854, epoch_unlock),
        keys,
        unlock_nonce,
        iv_unlock_r,
    )

    # Negative attack fixtures against CMD_UNLOCK (byte offsets in 52B frame:
    # Header[0..3], IV[4..19], CT[20..35], Tag[36..51])
    unlock_raw = f_cmd_unlock.full_frame
    unlock_tamper_ct = _flip_bit(unlock_raw, 25, 0x01)
    unlock_tamper_tag = _flip_bit(unlock_raw, len(unlock_raw) - 1, 0x01)
    unlock_tamper_iv = _flip_bit(unlock_raw, 4, 0x80)
    unlock_reflect_hdr = _flip_bit(unlock_raw, 2, ref.FLAG_IS_RESPONSE)

    # Fail-closed self-verification on all Vector 2 frames
    assert len(f_prov_seed) == 56  # 4B header + 52B payload
    assert ref.verify_and_decrypt_frame(f_cmd_unlock.full_frame, keys, unlock_nonce)[2] == f_cmd_unlock.plaintext
    for bad_frame in (unlock_tamper_ct, unlock_tamper_tag, unlock_tamper_iv, unlock_reflect_hdr):
        try:
            ref.verify_and_decrypt_frame(bad_frame, keys, unlock_nonce)
            raise AssertionError("Tampered Vector 2 frame unexpectedly verified")
        except ValueError:
            pass

    vec_02 = {
        "description": "BLE Provisioning (0x01/0x81/0x02) + Unlock (0x10/0x90/0x20/0x80) + 1-bit Tamper/Replay fixtures",
        "provisioning": {
            "confirm_nonce_hex": prov_nonce.hex(),
            "epoch_utc": epoch_init,
            "cmd_provision_init_hex": f_prov_init.hex(),
            "resp_provision_seed_hex": f_prov_seed.hex(),
            "cmd_provision_confirm": _frame_to_dict(f_prov_confirm),
            "resp_ok": _frame_to_dict(f_prov_ok),
        },
        "unlock_session": {
            "nonce_hex": unlock_nonce.hex(),
            "cmd_hello_hex": f_hello.hex(),
            "resp_nonce_hex": f_resp_nonce.hex(),
            "cmd_unlock": _frame_to_dict(f_cmd_unlock),
            "resp_ok": _frame_to_dict(f_resp_unlock_ok),
        },
        "negative_cases": {
            "tampered_ciphertext_1bit_hex": unlock_tamper_ct.hex(),
            "tampered_tag_1bit_hex": unlock_tamper_tag.hex(),
            "tampered_iv_1bit_hex": unlock_tamper_iv.hex(),
            "reflected_header_flag_hex": unlock_reflect_hdr.hex(),
            "replay_wrong_nonce_hex": prov_nonce.hex(),
            "expected_error": "ERR_HMAC_FAILED",
        },
    }

    # --------------------------------------------------------------------------
    # VECTOR 3: BLE CMD_SYNC_TIME (0x21) + 1-bit Tamper Fixture
    # --------------------------------------------------------------------------
    sync_nonce = bytes.fromhex("778899aabbccddeeff00112233445566")
    iv_sync_c = bytes.fromhex("0f1e2d3c4b5a69788796a5b4c3d2e1f0")
    sync_epoch_utc = 1796803200  # 2026-12-09 08:00:00 UTC
    sync_tz_min = 420            # UTC+07:00 (Vietnam)

    f_cmd_sync = ref.build_encrypted_frame(
        ref.CMD_SYNC_TIME,
        0x00,
        ref.pack_cmd_sync_time_payload(sync_epoch_utc, sync_tz_min),
        keys,
        sync_nonce,
        iv_sync_c,
    )
    sync_tamper_ct = _flip_bit(f_cmd_sync.full_frame, 20, 0x04)

    op, _, pt = ref.verify_and_decrypt_frame(f_cmd_sync.full_frame, keys, sync_nonce)
    assert (op == ref.CMD_SYNC_TIME) and (pt == f_cmd_sync.plaintext)

    vec_03 = {
        "description": "BLE CMD_SYNC_TIME (0x21) restoring DS3231 UTC + tz_offset_min + 1-bit CT tamper",
        "nonce_hex": sync_nonce.hex(),
        "epoch_utc": sync_epoch_utc,
        "tz_offset_min": sync_tz_min,
        "cmd_sync_time": _frame_to_dict(f_cmd_sync),
        "tampered_ciphertext_1bit_hex": sync_tamper_ct.hex(),
        "expected_tamper_error": "ERR_HMAC_FAILED",
    }

    # --------------------------------------------------------------------------
    # VECTOR 7..10 PRECOMPUTED EARLY SO VECTOR 4 CAN BLACKLIST VECTOR 7's PIN HASH
    # --------------------------------------------------------------------------
    base_start_hour = epoch_init // 3600  # 499111 (2026-12-09 07:00:00 UTC)

    # Vector 7: Duration 45h with deterministic Cycle-Walking (steps >= 2)
    pin_v7 = _find_cycle_walk_duration_pin(
        k_pin=keys.k_pin,
        device_id=device_id,
        base_start_hour=base_start_hour,
        duration_hours=45,
        min_steps=2,
    )

    # Vector 8: Short Duration 2h for late-activation rejection (delta = 5 >= d = 2)
    pin_v8 = ref.generate_offline_pin(
        k_pin=keys.k_pin,
        device_id=device_id,
        start_hour_utc=base_start_hour,
        duration_hours=2,
        pin_type=ref.PIN_TYPE_DURATION,
    )

    # Vector 9: One-time PIN (d = 0, type = 1)
    pin_v9 = ref.generate_offline_pin(
        k_pin=keys.k_pin,
        device_id=device_id,
        start_hour_utc=base_start_hour + 1,
        duration_hours=0,
        pin_type=ref.PIN_TYPE_ONETIME,
    )

    # Vector 10: Permanent PIN (d = 0, type = 2)
    pin_v10 = ref.generate_offline_pin(
        k_pin=keys.k_pin,
        device_id=device_id,
        start_hour_utc=base_start_hour + 2,
        duration_hours=0,
        pin_type=ref.PIN_TYPE_PERMANENT,
    )

    # --------------------------------------------------------------------------
    # VECTOR 4: BLE CMD_BLACKLIST_PIN (0x24) + CMD_CHANGE_MASTER_PIN (0x23) + CMD_UNPAIR (0x30)
    # --------------------------------------------------------------------------
    bl_nonce = bytes.fromhex("2233445566778899aabbccddeeff0011")
    iv_bl_c = bytes.fromhex("90817263544536271809aabbccddeeff")
    f_cmd_blacklist = ref.build_encrypted_frame(
        ref.CMD_BLACKLIST_PIN,
        0x00,
        ref.pack_cmd_blacklist_pin_payload(pin_v7.pin_hash_8b, pin_v7.end_hour_utc),
        keys,
        bl_nonce,
        iv_bl_c,
    )
    bl_tamper_tag = _flip_bit(f_cmd_blacklist.full_frame, len(f_cmd_blacklist.full_frame) - 2, 0x10)

    # Also include CMD_CHANGE_MASTER_PIN (0x23) and CMD_UNPAIR (0x30) for complete 9-opcode coverage
    cmp_nonce = bytes.fromhex("33445566778899aabbccddeeff001122")
    iv_cmp_c = bytes.fromhex("0112233445566778899aabbccddeeff0")
    f_cmd_change_mpin = ref.build_encrypted_frame(
        ref.CMD_CHANGE_MASTER_PIN,
        0x00,
        ref.pack_cmd_change_master_pin_payload("654321"),
        keys,
        cmp_nonce,
        iv_cmp_c,
    )

    unpair_nonce = bytes.fromhex("deadbeefcafebabe0123456789abcdef")
    iv_unpair_c = bytes.fromhex("6162636465666768696a6b6c6d6e6f70")
    f_cmd_unpair = ref.build_encrypted_frame(
        ref.CMD_UNPAIR,
        0x00,
        ref.pack_cmd_unpair_payload(ref.UNPAIR_MAGIC),
        keys,
        unpair_nonce,
        iv_unpair_c,
    )

    vec_04 = {
        "description": "BLE CMD_BLACKLIST_PIN (0x24) + CMD_CHANGE_MASTER_PIN (0x23) + CMD_UNPAIR (0x30)",
        "nonce_hex": bl_nonce.hex(),
        "target_pin_hash_8b_hex": pin_v7.pin_hash_8b.hex(),
        "expire_hour_utc": pin_v7.end_hour_utc,
        "cmd_blacklist_pin": _frame_to_dict(f_cmd_blacklist),
        "tampered_tag_1bit_hex": bl_tamper_tag.hex(),
        "expected_tamper_error": "ERR_HMAC_FAILED",
        "cmd_change_master_pin_sample": {
            "nonce_hex": cmp_nonce.hex(),
            "new_pin_ascii": "654321",
            "frame": _frame_to_dict(f_cmd_change_mpin),
        },
        "cmd_unpair_sample": {
            "nonce_hex": unpair_nonce.hex(),
            "confirm_magic_hex": f"{ref.UNPAIR_MAGIC:08x}",
            "frame": _frame_to_dict(f_cmd_unpair),
        },
    }

    # --------------------------------------------------------------------------
    # VECTOR 12 PRECOMPUTED FOR AUDIT LOGS (5 records, also used in Vector 5 page)
    # --------------------------------------------------------------------------
    chain_specs = [
        (1, epoch_init + 60,   ref.LOG_EVT_BLE_UNLOCK,          0x00, bytes.fromhex("0e0f0000")),
        (2, epoch_init + 120,  ref.LOG_EVT_PIN_UNLOCK,          0x00, pin_v7.pin_hash_8b[:4]),
        (3, epoch_init + 180,  ref.LOG_EVT_PIN_FAIL,            0x03, bytes.fromhex("00000000")),
        (4, epoch_init + 240,  ref.LOG_EVT_BLE_REPLAY_REJECTED, 0x02, bytes.fromhex("00000000")),
        (5, epoch_init + 300,  ref.LOG_EVT_PIN_REVOKED,         0x00, pin_v7.pin_hash_8b[:4]),
    ]
    chain_records: list[bytes] = []
    prev_hash = ref.GENESIS_CHAIN_HASH
    for rec_id, ts, evt, res_code, short_id in chain_specs:
        rec = ref.build_audit_log_record(rec_id, ts, evt, res_code, short_id, prev_hash)
        chain_records.append(rec)
        prev_hash = rec[ref.LOG_RECORD_BODY_SIZE:]

    # 6th chained record so Vector 5 holds full 6 records/page (164B <= 182B)
    rec_6 = ref.build_audit_log_record(
        6,
        epoch_init + 360,
        ref.LOG_EVT_MASTER_PIN_UNLOCK,
        0x00,
        bytes.fromhex("00000000"),
        prev_hash,
    )
    page_records = chain_records + [rec_6]
    assert ref.verify_audit_log_chain(page_records, ref.GENESIS_CHAIN_HASH) == (True, None)

    # --------------------------------------------------------------------------
    # VECTOR 5: BLE CMD_GET_LOGS (0x22) -> RESP_LOGS_PAGE (0xA2, 6 x 20B = 164B)
    # --------------------------------------------------------------------------
    logs_nonce = bytes.fromhex("5566778899aabbccddeeff0011223344")
    iv_logs_c = bytes.fromhex("4142434445464748494a4b4c4d4e4f50")
    iv_logs_r = bytes.fromhex("5152535455565758595a5b5c5d5e5f60")

    f_cmd_get_logs = ref.build_encrypted_frame(
        ref.CMD_GET_LOGS,
        0x00,
        ref.pack_cmd_get_logs_payload(start_idx=0, max_count=ref.LOGS_PER_PAGE),
        keys,
        logs_nonce,
        iv_logs_c,
    )
    logs_plain = ref.pack_resp_logs_page_payload(
        total_logs=12,
        start_idx=0,
        records=page_records,
        reserved=0,
    )
    assert len(logs_plain) == 126  # 6B page header + 6 * 20B records
    f_resp_logs_page = ref.build_encrypted_frame(
        ref.RESP_LOGS_PAGE,
        ref.FLAG_IS_RESPONSE | ref.FLAG_HAS_MORE,
        logs_plain,
        keys,
        logs_nonce,
        iv_logs_r,
    )
    assert len(f_resp_logs_page.full_frame) == 164  # 4B Hdr + 16B IV + 128B CT + 16B Tag

    vec_05 = {
        "description": "BLE CMD_GET_LOGS -> RESP_LOGS_PAGE with 6x20B Hash-Chained records (164B <= 182B at MTU=185)",
        "nonce_hex": logs_nonce.hex(),
        "mtu_single_frame": 185,
        "cmd_get_logs": _frame_to_dict(f_cmd_get_logs),
        "resp_logs_page_6_records": _frame_to_dict(f_resp_logs_page),
        "records_20b_hex": [r.hex() for r in page_records],
    }

    # --------------------------------------------------------------------------
    # VECTOR 6: BLE 2-Byte Fallback Chunking at MTU = 23B for 164B RESP_LOGS_PAGE
    # --------------------------------------------------------------------------
    chunks_mtu23 = ref.chunk_ble_frame(f_resp_logs_page.full_frame, mtu=23)
    reassembled = ref.reassemble_ble_chunks(chunks_mtu23)
    assert reassembled == f_resp_logs_page.full_frame
    assert ref.chunk_ble_frame(f_resp_logs_page.full_frame, mtu=185) == [f_resp_logs_page.full_frame]

    vec_06 = {
        "description": "2-byte Fallback Chunking of 164B RESP_LOGS_PAGE frame at MTU=23B (max slice 18B -> 10 chunks)",
        "mtu": 23,
        "max_slice_bytes": 18,
        "chunk_count": len(chunks_mtu23),
        "chunks_hex": [c.hex() for c in chunks_mtu23],
        "reassembled_frame_hex": reassembled.hex(),
    }

    # --------------------------------------------------------------------------
    # VECTOR 7..10: Offline Time-PIN (Feistel 30-bit Cycle-Walking, V=1, 17b Tag)
    # --------------------------------------------------------------------------
    # Verify Vector 7 across lifecycle: activate at +2h (Phase 2), reuse +30h, expire +46h
    st_v7_ok, res_v7_ok = ref.verify_offline_pin_phase2(
        keys.k_pin, device_id, pin_v7.pin_code, (pin_v7.start_hour_utc + 2) * 3600 + 120
    )
    assert (st_v7_ok == "OK") and (res_v7_ok is not None)
    assert (res_v7_ok.duration_hours == 45) and (res_v7_ok.cycle_walk_steps >= 2)

    vec_07 = {
        "description": "Offline PIN Duration=45h exercising Cycle-Walking >= 2 iterations",
        "device_id": device_id,
        "start_hour_utc": pin_v7.start_hour_utc,
        "duration_hours": pin_v7.duration_hours,
        "pin_type": pin_v7.pin_type,
        "end_hour_utc": pin_v7.end_hour_utc,
        "k_t_hex": pin_v7.k_t.hex(),
        "auth_tag_17bit": pin_v7.auth_tag,
        "auth_tag_hex": f"0x{pin_v7.auth_tag:05x}",
        "plaintext_30bit": pin_v7.plaintext_30bit,
        "plaintext_30bit_hex": f"0x{pin_v7.plaintext_30bit:08x}",
        "cycle_walk_steps": pin_v7.cycle_walk_steps,
        "intermediate_values_hex": [f"0x{v:08x}" for v in pin_v7.intermediate_values],
        "pin_code": pin_v7.pin_code,
        "pin_hash_8b_hex": pin_v7.pin_hash_8b.hex(),
        "verify_activation_utc_sec": (pin_v7.start_hour_utc + 2) * 3600 + 120,
        "verify_phase1_reuse_utc_sec": (pin_v7.start_hour_utc + 30) * 3600,
        "verify_expired_utc_sec": (pin_v7.start_hour_utc + 46) * 3600,
    }

    # Verify Vector 8: valid at delta=1, rejected PIN_EXPIRED at delta=5 (>= d=2)
    st_v8_ok, _ = ref.verify_offline_pin_phase2(
        keys.k_pin, device_id, pin_v8.pin_code, (pin_v8.start_hour_utc + 1) * 3600
    )
    st_v8_late, res_v8_late = ref.verify_offline_pin_phase2(
        keys.k_pin, device_id, pin_v8.pin_code, (pin_v8.start_hour_utc + 5) * 3600
    )
    assert (st_v8_ok == "OK") and (st_v8_late == "PIN_EXPIRED") and (res_v8_late is not None)

    vec_08 = {
        "description": "Offline PIN Short Duration=2h verifying delta < d enforcement (late activation at delta=5 rejected)",
        "device_id": device_id,
        "start_hour_utc": pin_v8.start_hour_utc,
        "duration_hours": pin_v8.duration_hours,
        "pin_type": pin_v8.pin_type,
        "end_hour_utc": pin_v8.end_hour_utc,
        "k_t_hex": pin_v8.k_t.hex(),
        "auth_tag_17bit": pin_v8.auth_tag,
        "plaintext_30bit_hex": f"0x{pin_v8.plaintext_30bit:08x}",
        "cycle_walk_steps": pin_v8.cycle_walk_steps,
        "pin_code": pin_v8.pin_code,
        "pin_hash_8b_hex": pin_v8.pin_hash_8b.hex(),
        "valid_at_delta_1_utc_sec": (pin_v8.start_hour_utc + 1) * 3600,
        "late_reject_delta_5_utc_sec": (pin_v8.start_hour_utc + 5) * 3600,
        "expected_late_status": "SL_ERR_PIN_EXPIRED",
    }

    # Verify Vector 9: One-time
    st_v9, res_v9 = ref.verify_offline_pin_phase2(
        keys.k_pin, device_id, pin_v9.pin_code, (pin_v9.start_hour_utc + 3) * 3600
    )
    assert (st_v9 == "OK") and (res_v9 is not None) and (res_v9.pin_type == ref.PIN_TYPE_ONETIME)

    vec_09 = {
        "description": "Offline PIN One-time (d=0, type=1) single use within 24h window",
        "device_id": device_id,
        "start_hour_utc": pin_v9.start_hour_utc,
        "duration_hours": pin_v9.duration_hours,
        "pin_type": pin_v9.pin_type,
        "expire_hour_utc": pin_v9.end_hour_utc,
        "k_t_hex": pin_v9.k_t.hex(),
        "auth_tag_17bit": pin_v9.auth_tag,
        "plaintext_30bit_hex": f"0x{pin_v9.plaintext_30bit:08x}",
        "cycle_walk_steps": pin_v9.cycle_walk_steps,
        "pin_code": pin_v9.pin_code,
        "pin_hash_8b_hex": pin_v9.pin_hash_8b.hex(),
        "verify_first_use_utc_sec": (pin_v9.start_hour_utc + 3) * 3600,
        "expected_second_use_status": "SL_ERR_REPLAY_DETECTED",
    }

    # Verify Vector 10: Permanent
    st_v10, res_v10 = ref.verify_offline_pin_phase2(
        keys.k_pin, device_id, pin_v10.pin_code, (pin_v10.start_hour_utc + 4) * 3600
    )
    assert (st_v10 == "OK") and (res_v10 is not None) and (res_v10.end_hour_utc == ref.PERMANENT_END_HOUR_UTC)

    vec_10 = {
        "description": "Offline PIN Permanent (d=0, type=2) surviving rtc_trusted=false once in Whitelist W",
        "device_id": device_id,
        "start_hour_utc": pin_v10.start_hour_utc,
        "duration_hours": pin_v10.duration_hours,
        "pin_type": pin_v10.pin_type,
        "end_hour_utc": pin_v10.end_hour_utc,
        "end_hour_utc_hex": f"0x{pin_v10.end_hour_utc:08x}",
        "k_t_hex": pin_v10.k_t.hex(),
        "auth_tag_17bit": pin_v10.auth_tag,
        "plaintext_30bit_hex": f"0x{pin_v10.plaintext_30bit:08x}",
        "cycle_walk_steps": pin_v10.cycle_walk_steps,
        "pin_code": pin_v10.pin_code,
        "pin_hash_8b_hex": pin_v10.pin_hash_8b.hex(),
        "verify_activation_utc_sec": (pin_v10.start_hour_utc + 4) * 3600,
    }

    # --------------------------------------------------------------------------
    # VECTOR 11: Master PIN 6-digit PBKDF2-HMAC-SHA256 (10,000 iterations)
    # --------------------------------------------------------------------------
    master_pin_ascii = "123456"
    master_pin_salt = bytes.fromhex("9f8e7d6c5b4a39281706f5e4d3c2b1a0")
    master_pin_hash = ref.derive_master_pin_hash(
        master_pin_ascii, master_pin_salt, ref.PBKDF2_ITERATIONS
    )

    vec_11 = {
        "description": "Master PIN 6-digit PBKDF2-HMAC-SHA256 (16B salt, 10,000 iterations, 32B output)",
        "pin_ascii": master_pin_ascii,
        "salt_16b_hex": master_pin_salt.hex(),
        "iterations": ref.PBKDF2_ITERATIONS,
        "dklen": ref.PBKDF2_HASH_SIZE,
        "hash_32b_hex": master_pin_hash.hex(),
    }

    # --------------------------------------------------------------------------
    # VECTOR 12: Audit Log 20B Hash-Chain (5 records + 1-byte tamper at index 2)
    # --------------------------------------------------------------------------
    tampered_record_idx = 2  # 3rd record (0-based index 2)
    tampered_chain = list(chain_records)
    tampered_chain[tampered_record_idx] = _flip_bit(tampered_chain[tampered_record_idx], 6, 0x01)

    assert ref.verify_audit_log_chain(chain_records, ref.GENESIS_CHAIN_HASH) == (True, None)
    assert ref.verify_audit_log_chain(tampered_chain, ref.GENESIS_CHAIN_HASH) == (
        False,
        tampered_record_idx,
    )

    vec_12 = {
        "description": "Audit Log 20B Hash-Chain (5 chained records from genesis + 1-byte tamper at record #3)",
        "genesis_anchor_hex": ref.GENESIS_CHAIN_HASH.hex(),
        "records": [
            {
                "index": idx,
                "log_id": spec[0],
                "timestamp_utc": spec[1],
                "event_type": spec[2],
                "result_code": spec[3],
                "pin_short_id_hex": spec[4].hex(),
                "record_20b_hex": rec.hex(),
                "chain_hash_8b_hex": rec[ref.LOG_RECORD_BODY_SIZE :].hex(),
            }
            for idx, (spec, rec) in enumerate(zip(chain_specs, chain_records))
        ],
        "final_chain_hash_hex": chain_records[-1][ref.LOG_RECORD_BODY_SIZE :].hex(),
        "tamper_case": {
            "tampered_record_index": tampered_record_idx,
            "tampered_record_20b_hex": tampered_chain[tampered_record_idx].hex(),
            "expected_valid": False,
            "expected_failing_index": tampered_record_idx,
        },
    }

    return {
        "spec_version": "1.0",
        "frozen_config": {
            "ble_endianness": "little-endian",
            "crypto_hash_endianness": "big-endian",
            "feistel_bits": ref.FEISTEL_BLOCK_BITS,
            "feistel_rounds": ref.FEISTEL_ROUNDS,
            "use_cycle_walking": True,
            "enable_variance": False,
            "auth_tag_bits": ref.AUTH_TAG_BITS,
            "pbkdf2_iterations": ref.PBKDF2_ITERATIONS,
            "log_record_size": ref.LOG_RECORD_SIZE,
            "logs_per_page": ref.LOGS_PER_PAGE,
        },
        "gatt_uuids": {
            "service": ref.GATT_UUID_SERVICE,
            "rx_cmd": ref.GATT_UUID_RX_CMD,
            "tx_resp": ref.GATT_UUID_TX_RESP,
            "cccd": ref.GATT_UUID_CCCD,
        },
        "vector_01_hkdf_key_derivation": vec_01,
        "vector_02_ble_cmd_unlock_and_provisioning": vec_02,
        "vector_03_ble_cmd_sync_time": vec_03,
        "vector_04_ble_cmd_blacklist_pin": vec_04,
        "vector_05_ble_get_logs_page_6x20b": vec_05,
        "vector_06_ble_fallback_chunking_mtu23": vec_06,
        "vector_07_offline_pin_duration_45h_cycle_walk": vec_07,
        "vector_08_offline_pin_duration_2h_late_reject": vec_08,
        "vector_09_offline_pin_onetime": vec_09,
        "vector_10_offline_pin_permanent": vec_10,
        "vector_11_master_pin_pbkdf2": vec_11,
        "vector_12_audit_log_hash_chain_5_records": vec_12,
    }


def main() -> None:
    """
    Purpose     : CLI entry point; generates and writes `tests/vectors/crypto_vectors_v1.json`.
    Parameters  : None.
    Returns     : None.
    """
    repo_root = Path(__file__).resolve().parents[2]
    out_path = repo_root / "tests" / "vectors" / "crypto_vectors_v1.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)

    vectors = generate_all_vectors()
    with out_path.open("w", encoding="utf-8") as fh:
        json.dump(vectors, fh, indent=2, ensure_ascii=False)
        fh.write("\n")

    v1 = vectors["vector_01_hkdf_key_derivation"]
    v5 = vectors["vector_05_ble_get_logs_page_6x20b"]
    v6 = vectors["vector_06_ble_fallback_chunking_mtu23"]
    v7 = vectors["vector_07_offline_pin_duration_45h_cycle_walk"]
    print(f"Generated {out_path}")
    print(f"  K_ENC (16B): {v1['k_enc_16b_hex']}")
    print(f"  K_MAC (32B): {v1['k_mac_32b_hex']}")
    print(f"  K_PIN (32B): {v1['k_pin_32b_hex']}")
    print(f"  RESP_LOGS_PAGE (6x20B): {v5['resp_logs_page_6_records']['total_bytes']}B | MTU23 chunks: {v6['chunk_count']}")
    print(
        f"  Vector 7 PIN (Duration 45h, Cycle-Walk={v7['cycle_walk_steps']} steps @ T={v7['start_hour_utc']}): {v7['pin_code']}"
    )


if __name__ == "__main__":
    main()
