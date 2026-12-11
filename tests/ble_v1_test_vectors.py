#!/usr/bin/env python3
"""
BLE Smart Lock v1.0 — Cross-Platform Cryptographic & Protocol Test Vectors
Matches:
  - Kiến trúc Bảo mật & Hệ thống BLE (Lock ESP32 & Mobile App)
  - Đặc tả Chi tiết GATT Profile, Gói tin Nhị phân & Giao thức Truyền tải Notify (v1.0)

Algorithms:
  - Key Derivation: HKDF-SHA256 (RFC 5869, salt = empty)
  - App-Layer Encryption: AES-128-CBC + PKCS#7 padding
  - App-Layer Auth: HMAC-SHA256 truncated to first 16 bytes (Encrypt-then-MAC)
  - Offline Guest PIN: TOTP RFC 6238 (HMAC-SHA1, Dynamic Truncation)
  - Offline Master PIN: PBKDF2-HMAC-SHA256 (10,000 iterations, 16B salt)
  - Endianness: Little-Endian (ESP32 & ARM Mobile)
"""

import hashlib
import hmac
import json
import os
import struct
from cryptography.hazmat.primitives import hashes, padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

PROTO_VERSION = 0x01

# Flags bitmask
FLAG_ENCRYPTED   = 0x01
FLAG_IS_RESPONSE = 0x02
FLAG_HAS_MORE    = 0x04

# Opcodes
CMD_PROVISION_INIT    = 0x01
RESP_PROVISION_SEED   = 0x81
CMD_PROVISION_CONFIRM = 0x02
CMD_HELLO             = 0x10
RESP_NONCE            = 0x90
CMD_UNLOCK            = 0x20
CMD_SYNC_TIME         = 0x21
CMD_GET_LOGS          = 0x22
RESP_LOGS_PAGE        = 0xA2
CMD_CHANGE_MASTER_PIN = 0x23
CMD_UNPAIR            = 0x30
RESP_OK               = 0x80
RESP_ERR              = 0xFF

UNPAIR_MAGIC = 0x554E5052  # "UNPR"


def hkdf_sha256(ikm: bytes, info: bytes, length: int, salt: bytes = b"") -> bytes:
    return HKDF(
        algorithm=hashes.SHA256(),
        length=length,
        salt=salt if salt else None,
        info=info,
    ).derive(ikm)


def aes_128_cbc_encrypt(key: bytes, iv: bytes, plaintext: bytes) -> bytes:
    assert len(key) == 16 and len(iv) == 16
    padder = padding.PKCS7(128).padder()
    padded = padder.update(plaintext) + padder.finalize()
    cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
    enc = cipher.encryptor()
    return enc.update(padded) + enc.finalize()


def aes_128_cbc_decrypt(key: bytes, iv: bytes, ciphertext: bytes) -> bytes:
    assert len(key) == 16 and len(iv) == 16 and len(ciphertext) % 16 == 0
    cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
    dec = cipher.decryptor()
    padded = dec.update(ciphertext) + dec.finalize()
    unpadder = padding.PKCS7(128).unpadder()
    return unpadder.update(padded) + unpadder.finalize()


def compute_hmac_tag(k_mac: bytes, header: bytes, nonce: bytes, iv: bytes, ciphertext: bytes) -> bytes:
    """Tag = HMAC-SHA256(K_MAC, Header[4B] || Nonce[16B] || IV[16B] || Ciphertext)[0..15]"""
    assert len(k_mac) == 32 and len(header) == 4 and len(nonce) == 16 and len(iv) == 16
    mac = hmac.new(k_mac, header + nonce + iv + ciphertext, hashlib.sha256).digest()
    return mac[:16]


def build_plain_frame(opcode: int, flags: int, payload: bytes) -> bytes:
    assert (flags & FLAG_ENCRYPTED) == 0
    header = struct.pack("<BBBB", PROTO_VERSION, opcode, flags, len(payload))
    return header + payload


def build_encrypted_frame(
    opcode: int,
    flags: int,
    plaintext: bytes,
    k_enc: bytes,
    k_mac: bytes,
    nonce: bytes,
    iv: bytes,
) -> dict:
    flags_eff = flags | FLAG_ENCRYPTED
    ciphertext = aes_128_cbc_encrypt(k_enc, iv, plaintext)
    header = struct.pack("<BBBB", PROTO_VERSION, opcode, flags_eff, len(ciphertext))
    tag = compute_hmac_tag(k_mac, header, nonce, iv, ciphertext)
    frame = header + iv + ciphertext + tag
    return {
        "header_hex": header.hex(),
        "iv_hex": iv.hex(),
        "plaintext_hex": plaintext.hex(),
        "ciphertext_hex": ciphertext.hex(),
        "hmac_tag_hex": tag.hex(),
        "full_frame_hex": frame.hex(),
        "total_bytes": len(frame),
    }


def verify_and_decrypt_frame(frame: bytes, k_enc: bytes, k_mac: bytes, nonce: bytes) -> tuple:
    """Verify-then-Decrypt with constant-time HMAC check."""
    if len(frame) < 4 + 16 + 16 + 16:
        raise ValueError("ERR_INVALID_FRAME: too short")
    ver, opcode, flags, payload_len = struct.unpack("<BBBB", frame[:4])
    if ver != PROTO_VERSION or (flags & FLAG_ENCRYPTED) == 0:
        raise ValueError("ERR_INVALID_FRAME: bad version or unencrypted")
    if len(frame) != 4 + 16 + payload_len + 16:
        raise ValueError("ERR_INVALID_FRAME: length mismatch")
    header = frame[:4]
    iv = frame[4:20]
    ciphertext = frame[20 : 20 + payload_len]
    rx_tag = frame[20 + payload_len :]

    expected_tag = compute_hmac_tag(k_mac, header, nonce, iv, ciphertext)
    if not hmac.compare_digest(rx_tag, expected_tag):
        raise ValueError("ERR_HMAC_FAILED")
    plaintext = aes_128_cbc_decrypt(k_enc, iv, ciphertext)
    return opcode, flags, plaintext


def chunk_notify_frame(frame: bytes, mtu: int = 23) -> list:
    """Fallback 2-byte Transport Sub-Header chunking when negotiated MTU < len(frame) + 3."""
    if mtu >= len(frame) + 3:
        return [frame]
    max_slice = mtu - 5  # ATT Notify overhead (3B) + Sub-Header (2B)
    assert max_slice > 0
    slices = [frame[i : i + max_slice] for i in range(0, len(frame), max_slice)]
    total = len(slices)
    return [struct.pack("<BB", idx, total) + sl for idx, sl in enumerate(slices)]


def reassemble_notify_chunks(chunks: list) -> bytes:
    total = chunks[0][1]
    assert len(chunks) == total
    out = bytearray()
    for expected_idx, ch in enumerate(chunks):
        idx, tot = struct.unpack("<BB", ch[:2])
        assert idx == expected_idx and tot == total
        out.extend(ch[2:])
    return bytes(out)


def totp_rfc6238(k_totp: bytes, epoch_utc: int, step_sec: int = 30, digits: int = 6) -> dict:
    counter = epoch_utc // step_sec
    msg = struct.pack(">Q", counter)  # RFC 4226/6238 uses Big-Endian 8-byte counter
    digest = hmac.new(k_totp, msg, hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    code_int = (struct.unpack(">I", digest[offset : offset + 4])[0] & 0x7FFFFFFF) % (10 ** digits)
    return {
        "epoch_utc": epoch_utc,
        "step_sec": step_sec,
        "counter": counter,
        "hmac_sha1_hex": digest.hex(),
        "offset": offset,
        "digits": digits,
        "pin_code": f"{code_int:0{digits}d}",
    }


def main():
    # Deterministic root inputs for reproducible cross-platform unit tests
    master_seed = bytes.fromhex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")

    # 1. Key Hierarchy (HKDF-SHA256)
    k_enc  = hkdf_sha256(master_seed, b"BLE_ENC_V1",  16)
    k_mac  = hkdf_sha256(master_seed, b"BLE_MAC_V1",  32)
    k_totp = hkdf_sha256(master_seed, b"PIN_TOTP_V1", 20)

    # 2. Provisioning Flow
    prov_nonce = bytes.fromhex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf")
    iv_prov_c  = bytes.fromhex("11223344556677889900aabbccddeeff")
    iv_prov_r  = bytes.fromhex("ffeeddccbbaa00998877665544332211")
    epoch_init = 1796799600  # 2026-12-09 07:00:00 UTC

    f_prov_init = build_plain_frame(CMD_PROVISION_INIT, 0x00, b"")
    f_prov_seed = build_plain_frame(RESP_PROVISION_SEED, FLAG_IS_RESPONSE, master_seed + prov_nonce)
    v_prov_confirm = build_encrypted_frame(
        CMD_PROVISION_CONFIRM, 0x00,
        struct.pack("<II", epoch_init, 0),
        k_enc, k_mac, prov_nonce, iv_prov_c
    )
    v_prov_ok = build_encrypted_frame(
        RESP_OK, FLAG_IS_RESPONSE,
        struct.pack("<BBHI", CMD_PROVISION_CONFIRM, 0x00, 3900, epoch_init),
        k_enc, k_mac, prov_nonce, iv_prov_r
    )

    # 3. Normal Unlock Transaction
    unlock_nonce = bytes.fromhex("102030405060708090a0b0c0d0e0f001")
    iv_unlock_c  = bytes.fromhex("2122232425262728292a2b2c2d2e2f30")
    iv_unlock_r  = bytes.fromhex("3132333435363738393a3b3c3d3e3f40")
    epoch_unlock = 1796800000

    f_hello = build_plain_frame(CMD_HELLO, 0x00, b"")
    f_resp_nonce = build_plain_frame(
        RESP_NONCE, FLAG_IS_RESPONSE,
        unlock_nonce + struct.pack("<BB", 0x00, 90)
    )
    v_cmd_unlock = build_encrypted_frame(
        CMD_UNLOCK, 0x00,
        struct.pack("<BBH", 0x01, 5, 0),
        k_enc, k_mac, unlock_nonce, iv_unlock_c
    )
    v_resp_unlock_ok = build_encrypted_frame(
        RESP_OK, FLAG_IS_RESPONSE,
        struct.pack("<BBHI", CMD_UNLOCK, 0x01, 3854, epoch_unlock),
        k_enc, k_mac, unlock_nonce, iv_unlock_r
    )

    # 4. Paginated Pull-over-Notify (CMD_GET_LOGS -> RESP_LOGS_PAGE with 8 records = 148B)
    logs_nonce = bytes.fromhex("5566778899aabbccddeeff0011223344")
    iv_logs_c  = bytes.fromhex("4142434445464748494a4b4c4d4e4f50")
    iv_logs_r  = bytes.fromhex("5152535455565758595a5b5c5d5e5f60")

    v_cmd_get_logs = build_encrypted_frame(
        CMD_GET_LOGS, 0x00,
        struct.pack("<HB", 0, 8),
        k_enc, k_mac, logs_nonce, iv_logs_c
    )

    # 8 Audit Log records (12B each = 96B)
    log_records = b"".join([
        struct.pack("<HIBBI", i, epoch_unlock - (8 - i) * 600, (i % 4) + 1, 0x00, 3850 + i)
        for i in range(8)
    ])
    logs_page_plain = struct.pack("<HHBB", 20, 0, 8, 0) + log_records  # 6 + 96 = 102B
    v_resp_logs_page = build_encrypted_frame(
        RESP_LOGS_PAGE, FLAG_IS_RESPONSE | FLAG_HAS_MORE,
        logs_page_plain,
        k_enc, k_mac, logs_nonce, iv_logs_r
    )

    # 4B. Fallback Chunking (MTU = 23B) on the 148B RESP_LOGS_PAGE
    logs_frame_bytes = bytes.fromhex(v_resp_logs_page["full_frame_hex"])
    chunks_mtu23 = chunk_notify_frame(logs_frame_bytes, mtu=23)
    reassembled = reassemble_notify_chunks(chunks_mtu23)
    assert reassembled == logs_frame_bytes

    # 5. Authenticated Unpair
    unpair_nonce = bytes.fromhex("deadbeefcafebabe0123456789abcdef")
    iv_unpair_c  = bytes.fromhex("6162636465666768696a6b6c6d6e6f70")
    v_cmd_unpair = build_encrypted_frame(
        CMD_UNPAIR, 0x00,
        struct.pack("<I", UNPAIR_MAGIC),
        k_enc, k_mac, unpair_nonce, iv_unpair_c
    )

    # 6. Offline Guest TOTP (RFC 6238) & Offline Master PIN (PBKDF2)
    totp_30s_6d = totp_rfc6238(k_totp, epoch_unlock, step_sec=30, digits=6)
    totp_1h_8d  = totp_rfc6238(k_totp, epoch_unlock, step_sec=3600, digits=8)

    master_pin_salt = bytes.fromhex("9f8e7d6c5b4a39281706f5e4d3c2b1a0")
    master_pin_hash = hashlib.pbkdf2_hmac("sha256", b"123456", master_pin_salt, 10000, dklen=32)

    # ==========================================================
    # SELF-TESTS (Positive + Negative Security Verification)
    # ==========================================================
    # Positive decrypt checks
    op, fl, pt = verify_and_decrypt_frame(bytes.fromhex(v_cmd_unlock["full_frame_hex"]), k_enc, k_mac, unlock_nonce)
    assert op == CMD_UNLOCK and fl == FLAG_ENCRYPTED and pt == struct.pack("<BBH", 0x01, 5, 0)

    op, fl, pt = verify_and_decrypt_frame(bytes.fromhex(v_resp_unlock_ok["full_frame_hex"]), k_enc, k_mac, unlock_nonce)
    assert op == RESP_OK and fl == (FLAG_ENCRYPTED | FLAG_IS_RESPONSE)
    assert struct.unpack("<BBHI", pt) == (CMD_UNLOCK, 0x01, 3854, epoch_unlock)

    op, fl, pt = verify_and_decrypt_frame(logs_frame_bytes, k_enc, k_mac, logs_nonce)
    assert op == RESP_LOGS_PAGE and (fl & FLAG_HAS_MORE) != 0 and len(pt) == 102
    assert len(logs_frame_bytes) == 148 and len(logs_frame_bytes) <= 182

    # Negative Test 1: 1-bit flip in Ciphertext MUST fail HMAC
    tampered = bytearray(bytes.fromhex(v_cmd_unlock["full_frame_hex"]))
    tampered[25] ^= 0x01
    try:
        verify_and_decrypt_frame(bytes(tampered), k_enc, k_mac, unlock_nonce)
        raise AssertionError("Tampered ciphertext unexpectedly passed!")
    except ValueError as e:
        assert "ERR_HMAC_FAILED" in str(e)

    # Negative Test 2: Reflection Attack (flipping IS_RESPONSE flag) MUST fail HMAC
    reflected = bytearray(bytes.fromhex(v_cmd_unlock["full_frame_hex"]))
    reflected[2] |= FLAG_IS_RESPONSE
    try:
        verify_and_decrypt_frame(bytes(reflected), k_enc, k_mac, unlock_nonce)
        raise AssertionError("Reflected frame unexpectedly passed!")
    except ValueError as e:
        assert "ERR_HMAC_FAILED" in str(e)

    # Negative Test 3: Wrong Nonce (Replay) MUST fail HMAC
    try:
        verify_and_decrypt_frame(bytes.fromhex(v_cmd_unlock["full_frame_hex"]), k_enc, k_mac, prov_nonce)
        raise AssertionError("Replayed frame with wrong nonce unexpectedly passed!")
    except ValueError as e:
        assert "ERR_HMAC_FAILED" in str(e)

    # Export JSON
    vectors = {
        "spec_version": "1.0",
        "endianness": "little-endian",
        "gatt_uuids": {
            "service": "7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F",
            "rx_cmd":  "7A100002-4E2B-4C8F-9A3D-8F1C2B3D4E5F",
            "tx_resp": "7A100003-4E2B-4C8F-9A3D-8F1C2B3D4E5F",
            "cccd":    "0x2902"
        },
        "vector_1_key_hierarchy_hkdf_sha256": {
            "master_seed_hex": master_seed.hex(),
            "salt_hex": "",
            "k_enc_16B_hex": k_enc.hex(),
            "k_mac_32B_hex": k_mac.hex(),
            "k_totp_20B_hex": k_totp.hex(),
        },
        "vector_2_provisioning": {
            "confirm_nonce_hex": prov_nonce.hex(),
            "epoch_utc": epoch_init,
            "cmd_provision_init_hex": f_prov_init.hex(),
            "resp_provision_seed_hex": f_prov_seed.hex(),
            "cmd_provision_confirm": v_prov_confirm,
            "resp_ok": v_prov_ok,
        },
        "vector_3_unlock_transaction": {
            "nonce_hex": unlock_nonce.hex(),
            "cmd_hello_hex": f_hello.hex(),
            "resp_nonce_hex": f_resp_nonce.hex(),
            "cmd_unlock": v_cmd_unlock,
            "resp_ok": v_resp_unlock_ok,
        },
        "vector_4_paginated_logs_notify": {
            "nonce_hex": logs_nonce.hex(),
            "cmd_get_logs": v_cmd_get_logs,
            "resp_logs_page_8_records": v_resp_logs_page,
            "fallback_mtu23_chunk_count": len(chunks_mtu23),
            "fallback_mtu23_chunks_hex": [c.hex() for c in chunks_mtu23],
        },
        "vector_5_authenticated_unpair": {
            "nonce_hex": unpair_nonce.hex(),
            "confirm_magic_hex": f"{UNPAIR_MAGIC:08x}",
            "cmd_unpair": v_cmd_unpair,
        },
        "vector_6_offline_pins": {
            "totp_rfc6238_30s_6digits": totp_30s_6d,
            "totp_rfc6238_1h_8digits": totp_1h_8d,
            "master_pin_pbkdf2_sha256": {
                "pin_ascii": "123456",
                "salt_16B_hex": master_pin_salt.hex(),
                "iterations": 10000,
                "dklen": 32,
                "hash_32B_hex": master_pin_hash.hex(),
            }
        }
    }

    out_json = "/working_dir/c_ccf5098a390e5cbe/artifacts/file_generation/ttl=63d/output/ble_v1_test_vectors.json"
    with open(out_json, "w", encoding="utf-8") as f:
        json.dump(vectors, f, indent=2, ensure_ascii=False)

    print("ALL SELF-TESTS PASSED (Positive + Tamper + Reflection + Replay + Chunking)!")
    print(f"K_ENC  (16B): {k_enc.hex()}")
    print(f"K_MAC  (32B): {k_mac.hex()}")
    print(f"K_TOTP (20B): {k_totp.hex()}")
    print(f"CMD_UNLOCK (52B): {v_cmd_unlock['full_frame_hex']}")
    print(f"RESP_OK    (52B): {v_resp_unlock_ok['full_frame_hex']}")
    print(f"RESP_LOGS_PAGE (148B, 8 logs): {v_resp_logs_page['total_bytes']}B | MTU23 chunks: {len(chunks_mtu23)}")
    print(f"TOTP (30s, 6d @ {epoch_unlock}): {totp_30s_6d['pin_code']}")
    print(f"TOTP (1h,  8d @ {epoch_unlock}): {totp_1h_8d['pin_code']}")
    print(f"PBKDF2 Master PIN ('123456'): {master_pin_hash.hex()}")


if __name__ == "__main__":
    main()