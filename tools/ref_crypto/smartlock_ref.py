#!/usr/bin/env python3
"""
================================================================================
MODULE      : smartlock_ref.py
TITLE       : Offline Smart Door Lock v1.0 — Reference Cryptographic & Protocol Engine
SPEC REF    : Frozen Single Source of Truth (SPEC v1.0 / Doc #1-#6)
COMPATIBLE  : Python 3.11+ (cryptography, stdlib hashlib/hmac/struct)
================================================================================

PURPOSE:
    Provides the canonical, deterministic Python reference implementation for all
    cryptographic primitives, BLE v1.0 binary framing, 2-byte fallback chunking,
    Offline Time-PIN (Tweak-StartHour 30-bit 6-round Cycle-Walking Feistel),
    PBKDF2 Master PIN hashing, and 20-byte hash-chained Audit Log records.

    All outputs produced by this module serve as the Single Source of Truth for
    cross-verifying:
      - ESP32 Firmware C implementation (firmware/components/sl_sec/src/*.c)
      - Mobile Host App Dart implementation (app/ — pointycastle)

FROZEN COMPILE-TIME PARAMETERS (ZERO DRIFT):
    1. Endianness Contract:
       - Little-Endian ('<') : All BLE binary headers/payloads, GATT multi-byte
                               fields, and 20B Audit Log records.
       - Big-Endian    ('>') : All cryptographic hash/MAC domain inputs:
                               HKDF salt = uint32_BE(device_id), Feistel Tweak
                               inputs, AuthTag inputs, and Round-F inputs.
    2. Key Hierarchy (HKDF-SHA256, RFC 5869):
       - K_ENC (16B) : info = b"BLE_ENC_V1"     (AES-128-CBC)
       - K_MAC (32B) : info = b"BLE_MAC_V1"     (HMAC-SHA256 BLE Tag)
       - K_PIN (32B) : info = b"PIN_FEISTEL_V1" (Offline Time-PIN + PinHash_8B)
    3. Offline Time-PIN:
       - 30-bit balanced alternating Feistel (15b L + 15b R), 6 rounds (i=0..5)
       - use_cycle_walking = True  (covers uniform domain 000000000..999999999)
       - enable_variance   = False (V = 1, AuthTag = 17 bits, FAR ~ 1 / 62,893)
       - Bounded Cycle-Walking loop: MAX_CYCLE_WALK_STEPS = 64
    4. Master PIN:
       - Fixed 6 ASCII digits, PBKDF2-HMAC-SHA256, 16B salt, 10,000 iterations
    5. Audit Log:
       - Fixed 20B record, ring buffer of 200 records, 6 records/BLE page (164B)

SECURITY & SAFETY INVARIANTS (MISRA-C:2012 STYLE):
    - Fail-closed validation: All public functions validate argument types,
      exact byte lengths, integer ranges, and buffer boundaries up front.
    - Constant-time MAC/Tag/Hash verification via hmac.compare_digest() BEFORE
      any AES decryption or state transition (Encrypt-then-MAC).
    - Bounded iteration on Cycle-Walking (MAX_CYCLE_WALK_STEPS = 64) prevents
      unbounded loops on corrupted keys or fault injection.
================================================================================
"""

from __future__ import annotations

import hashlib
import hmac
import struct
from dataclasses import dataclass
from typing import Final

from cryptography.hazmat.primitives import hashes, padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

# ==============================================================================
# SECTION 1: FROZEN PROTOCOL, CRYPTO & STORAGE CONSTANTS (ALIGNED WITH sl_types.h)
# ==============================================================================

PROTO_VERSION: Final[int] = 0x01

# Binary frame header length: [Version(1B) | Opcode(1B) | Flags(1B) | PayloadLen(1B)]
BLE_HEADER_SIZE: Final[int] = 4

# BLE frame Flags bitmask (Offset 2 in 4-byte Header)
FLAG_ENCRYPTED: Final[int] = 0x01    # Bit 0: Frame uses Encrypt-then-MAC (Mode B)
FLAG_IS_RESPONSE: Final[int] = 0x02  # Bit 1: Direction Lock -> App (anti-reflection)
FLAG_HAS_MORE: Final[int] = 0x04     # Bit 2: Additional Audit Log pages available
FLAG_VALID_MASK: Final[int] = 0x07   # Bits 3..7 are reserved and MUST be 0

# BLE Opcodes: App -> Lock Commands (0x01..0x3F)
CMD_PROVISION_INIT: Final[int] = 0x01
CMD_PROVISION_CONFIRM: Final[int] = 0x02
CMD_HELLO: Final[int] = 0x10
CMD_UNLOCK: Final[int] = 0x20
CMD_SYNC_TIME: Final[int] = 0x21
CMD_GET_LOGS: Final[int] = 0x22
CMD_CHANGE_MASTER_PIN: Final[int] = 0x23
CMD_BLACKLIST_PIN: Final[int] = 0x24
CMD_UNPAIR: Final[int] = 0x30

# BLE Opcodes: Lock -> App Responses (0x80..0xFF)
RESP_OK: Final[int] = 0x80
RESP_PROVISION_SEED: Final[int] = 0x81
RESP_NONCE: Final[int] = 0x90
RESP_LOGS_PAGE: Final[int] = 0xA2
RESP_ERR: Final[int] = 0xFF

# BLE Error Codes carried inside RESP_ERR payload (ref_opcode || err_code)
ERR_INVALID_FRAME: Final[int] = 0x01
ERR_NONCE_INVALID: Final[int] = 0x02
ERR_HMAC_FAILED: Final[int] = 0x03
ERR_DECRYPT_FAILED: Final[int] = 0x04
ERR_INVALID_STATE: Final[int] = 0x05
ERR_STORAGE_FAIL: Final[int] = 0x06
ERR_MOTOR_JAM: Final[int] = 0x07
ERR_RATE_LIMITED: Final[int] = 0x08

# Audit Log Event Types (9 frozen event codes, matching sl_log_event_t)
LOG_EVT_BLE_UNLOCK: Final[int] = 0x01
LOG_EVT_PIN_UNLOCK: Final[int] = 0x02
LOG_EVT_MASTER_PIN_UNLOCK: Final[int] = 0x03
LOG_EVT_PIN_FAIL: Final[int] = 0x04
LOG_EVT_LOCKOUT_TRIGGERED: Final[int] = 0x05
LOG_EVT_BLE_REPLAY_REJECTED: Final[int] = 0x06
LOG_EVT_PIN_REVOKED: Final[int] = 0x07
LOG_EVT_RTC_TAMPER: Final[int] = 0x08
LOG_EVT_DOOR_FORCED_OPEN: Final[int] = 0x09

# Offline Time-PIN Policy Types (2-bit field in 30-bit plaintext, matching sl_pin_type_t)
PIN_TYPE_DURATION: Final[int] = 0x00   # Multi-use during [T, T + duration_hours)
PIN_TYPE_ONETIME: Final[int] = 0x01    # Single-use within 24h activation window
PIN_TYPE_PERMANENT: Final[int] = 0x02  # Activate within 24h, valid forever

# Cryptographic Buffer & Key Sizes (in bytes)
KEY_SIZE_16B: Final[int] = 16
KEY_SIZE_32B: Final[int] = 32
NONCE_SIZE: Final[int] = 16
IV_SIZE: Final[int] = 16
MAC_TAG_SIZE: Final[int] = 16
AES_BLOCK_SIZE: Final[int] = 16
AES_BLOCK_BITS: Final[int] = 128

# HKDF-SHA256 Domain Separation Info Strings (ASCII)
HKDF_INFO_BLE_ENC: Final[bytes] = b"BLE_ENC_V1"
HKDF_INFO_BLE_MAC: Final[bytes] = b"BLE_MAC_V1"
HKDF_INFO_PIN_FEISTEL: Final[bytes] = b"PIN_FEISTEL_V1"

# Offline PIN & Master PIN Sizes / Limits
PIN_HASH_SIZE: Final[int] = 8
PIN_DIGITS_LEN: Final[int] = 9
MASTER_PIN_LEN: Final[int] = 6
PBKDF2_SALT_SIZE: Final[int] = 16
PBKDF2_HASH_SIZE: Final[int] = 32
PBKDF2_ITERATIONS: Final[int] = 10000

# Offline Time-PIN Feistel 30-bit Cycle-Walking Parameters (V = 1, AuthTag = 17b)
FEISTEL_BLOCK_BITS: Final[int] = 30
FEISTEL_HALF_BITS: Final[int] = 15
FEISTEL_HALF_MASK: Final[int] = 0x7FFF          # 15-bit mask: (1 << 15) - 1
FEISTEL_ROUNDS: Final[int] = 6                  # 6 alternating rounds (i = 0..5)
AUTH_TAG_BITS: Final[int] = 17
AUTH_TAG_MASK: Final[int] = 0x1FFFF             # 17-bit mask: (1 << 17) - 1
DURATION_MASK: Final[int] = 0x3FF               # 10-bit mask: max 1023
PIN_TYPE_MASK: Final[int] = 0x03                # 2-bit mask
PIN_DOMAIN_LIMIT: Final[int] = 1_000_000_000    # 10^9 uniform decimal PIN space
MAX_CYCLE_WALK_STEPS: Final[int] = 64           # MISRA bounded-loop upper limit
DURATION_MIN_HOURS: Final[int] = 1
DURATION_MAX_HOURS: Final[int] = 672            # 28 days * 24h
ACTIVATION_WINDOW_HOURS: Final[int] = 24
PERMANENT_END_HOUR_UTC: Final[int] = 0xFFFFFFFF

# Audit Log & BLE Transport Framing Bounds
AUDIT_LOG_MAX_ITEMS: Final[int] = 200
LOG_RECORD_BODY_SIZE: Final[int] = 12           # log_id(2)+ts(4)+evt(1)+res(1)+id(4)
CHAIN_HASH_SIZE: Final[int] = 8
LOG_RECORD_SIZE: Final[int] = 20                # 12B body + 8B chain_hash
LOGS_PER_PAGE: Final[int] = 6                   # Max 6 records -> 164B <= 182B MTU
GENESIS_CHAIN_HASH: Final[bytes] = b"\x00" * CHAIN_HASH_SIZE

# BLE Transport & Protocol Constants
PROVISION_CONFIRM_MAGIC: Final[int] = 0x4F4B3031  # ASCII "OK01" LE wire order
UNPAIR_MAGIC: Final[int] = 0x554E5052             # ASCII "UNPR"
RTC_MAX_FUTURE_JUMP_SEC: Final[int] = 365 * 86400
ATT_NOTIFY_OVERHEAD: Final[int] = 3               # ATT Opcode(1B) + Handle(2B)
CHUNK_SUBHEADER_SIZE: Final[int] = 2            # ChunkIdx(1B) + TotalChunks(1B)
MTU_NO_CHUNK_THRESHOLD: Final[int] = 185        # ATT payload = 182B
BLE_MAX_FRAME_SIZE: Final[int] = 256            # Static RX/TX buffer cap (MISRA)

# GATT 128-bit UUIDs (Single Source of Truth shared with Firmware & Flutter)
GATT_UUID_SERVICE: Final[str] = "7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F"
GATT_UUID_RX_CMD: Final[str] = "7A100002-4E2B-4C8F-9A3D-8F1C2B3D4E5F"
GATT_UUID_TX_RESP: Final[str] = "7A100003-4E2B-4C8F-9A3D-8F1C2B3D4E5F"
GATT_UUID_CCCD: Final[str] = "0x2902"


# ==============================================================================
# SECTION 2: DATA STRUCTURES & VALIDATION HELPERS
# ==============================================================================


@dataclass(frozen=True)
class KeySet:
    """
    Independent cryptographic key triple derived via HKDF-SHA256 from Master_Seed.

    Attributes:
        device_id : 32-bit unsigned lock identifier (last 4 bytes of BLE MAC).
        k_enc     : 16-byte AES-128-CBC encryption key for BLE App Layer.
        k_mac     : 32-byte HMAC-SHA256 authentication key for BLE App Layer.
        k_pin     : 32-byte root secret for Offline Time-PIN Feistel & PinHash_8B.
    """

    device_id: int
    k_enc: bytes
    k_mac: bytes
    k_pin: bytes


@dataclass(frozen=True)
class EncryptedFrame:
    """
    Complete BLE v1.0 Encrypt-then-MAC frame components for vector inspection.

    Attributes:
        header     : 4-byte Little-Endian frame header [Ver, Opcode, Flags, PayloadLen].
        iv         : 16-byte AES-128-CBC initialization vector.
        plaintext  : Original unpadded Little-Endian payload bytes.
        ciphertext : PKCS#7-padded AES-128-CBC ciphertext bytes (multiple of 16B).
        tag        : 16-byte truncated HMAC-SHA256 authentication tag.
        full_frame : Concatenated wire frame (header || iv || ciphertext || tag).
    """

    header: bytes
    iv: bytes
    plaintext: bytes
    ciphertext: bytes
    tag: bytes
    full_frame: bytes


@dataclass(frozen=True)
class GeneratedPinResult:
    """
    Output of Offline Time-PIN generation including Cycle-Walking trace metadata.

    Attributes:
        pin_code            : 9-digit zero-padded decimal ASCII PIN string.
        pin_int             : Integer representation in [0, 999999999].
        pin_hash_8b         : 8-byte SHA-256(K_PIN || uint32_BE(pin_int))[:8] lookup hash.
        start_hour_utc      : Floor(UnixTime_start / 3600) used as Feistel Tweak T.
        duration_hours      : Duration in hours (1..672 for Duration, 0 otherwise).
        pin_type            : Policy type (0=Duration, 1=One-time, 2=Permanent).
        end_hour_utc        : Expiry UTC hour, or 0xFFFFFFFF for Permanent.
        k_t                 : 32-byte per-hour tweak session key.
        auth_tag            : 17-bit integer AuthTag embedded in plaintext.
        plaintext_30bit     : Packed 30-bit integer before Feistel encryption.
        cycle_walk_steps    : Number of 6-round Feistel invocations (>= 1).
        intermediate_values : Tuple of 30-bit outputs per Cycle-Walking step.
    """

    pin_code: str
    pin_int: int
    pin_hash_8b: bytes
    start_hour_utc: int
    duration_hours: int
    pin_type: int
    end_hour_utc: int
    k_t: bytes
    auth_tag: int
    plaintext_30bit: int
    cycle_walk_steps: int
    intermediate_values: tuple[int, ...]


@dataclass(frozen=True)
class DecodedPinResult:
    """
    Output of Phase 2 Feistel candidate verification at a specific start hour.

    Attributes:
        status           : "OK" if valid, or "PIN_EXPIRED" if tag valid but delta >= d.
        pin_type         : Decoded policy type (0=Duration, 1=One-time, 2=Permanent).
        start_hour_utc   : Matched candidate StartHour T.
        duration_hours   : Decoded duration in hours (1..672 for Duration, 0 otherwise).
        end_hour_utc     : Computed expiry UTC hour (or 0xFFFFFFFF for Permanent).
        auth_tag         : Verified 17-bit AuthTag integer.
        cycle_walk_steps : Number of inverse Cycle-Walking decrypt steps taken.
    """

    status: str  # "OK" | "PIN_EXPIRED"
    pin_type: int
    start_hour_utc: int
    duration_hours: int
    end_hour_utc: int
    auth_tag: int
    cycle_walk_steps: int


def _require_bytes(data: bytes, expected_len: int, name: str) -> None:
    """
    Purpose     : Validate that an argument is a `bytes` object of exact length.
    Parameters  :
        data         [in] : bytes, byte buffer to check.
        expected_len [in] : int, exact required length in bytes (>= 0).
        name         [in] : str, parameter name used in diagnostic error messages.
    Returns     : None.
    Raises      : TypeError if not `bytes`; ValueError if length mismatches.
    """
    if not isinstance(data, bytes):
        raise TypeError(f"{name} must be bytes, got {type(data).__name__}")
    if len(data) != expected_len:
        raise ValueError(f"{name} must be {expected_len} bytes, got {len(data)}")


def _require_u32(val: int, name: str) -> None:
    """
    Purpose     : Validate that an integer fits in unsigned 32-bit range [0, 0xFFFFFFFF].
    Parameters  :
        val  [in] : int (non-bool), integer value to validate.
        name [in] : str, parameter name used in diagnostic error messages.
    Returns     : None.
    Raises      : TypeError if bool or non-int; ValueError if outside uint32 bounds.
    """
    if isinstance(val, bool) or not isinstance(val, int):
        raise TypeError(f"{name} must be int")
    if (val < 0) or (val > 0xFFFFFFFF):
        raise ValueError(f"{name} out of uint32 range: {val}")


def _require_u16(val: int, name: str) -> None:
    """
    Purpose     : Validate that an integer fits in unsigned 16-bit range [0, 0xFFFF].
    Parameters  :
        val  [in] : int (non-bool), integer value to validate.
        name [in] : str, parameter name used in diagnostic error messages.
    Returns     : None.
    Raises      : TypeError if bool or non-int; ValueError if outside uint16 bounds.
    """
    if isinstance(val, bool) or not isinstance(val, int):
        raise TypeError(f"{name} must be int")
    if (val < 0) or (val > 0xFFFF):
        raise ValueError(f"{name} out of uint16 range: {val}")


def _require_u8(val: int, name: str) -> None:
    """
    Purpose     : Validate that an integer fits in unsigned 8-bit range [0, 0xFF].
    Parameters  :
        val  [in] : int (non-bool), integer value to validate.
        name [in] : str, parameter name used in diagnostic error messages.
    Returns     : None.
    Raises      : TypeError if bool or non-int; ValueError if outside uint8 bounds.
    """
    if isinstance(val, bool) or not isinstance(val, int):
        raise TypeError(f"{name} must be int")
    if (val < 0) or (val > 0xFF):
        raise ValueError(f"{name} out of uint8 range: {val}")


def _validate_ascii_digits(pin_str: str, expected_len: int, name: str) -> None:
    """
    Purpose     : Validate a fixed-length string contains only ASCII digits '0'..'9'.
    Parameters  :
        pin_str      [in] : str, PIN string to validate.
        expected_len [in] : int, exact required character count (e.g., 6 or 9).
        name         [in] : str, parameter name used in diagnostic error messages.
    Returns     : None.
    Raises      : TypeError if not `str`; ValueError on length or non-ASCII-digit char.
    """
    if not isinstance(pin_str, str):
        raise TypeError(f"{name} must be str")
    if len(pin_str) != expected_len:
        raise ValueError(f"{name} must be {expected_len} digits, got {len(pin_str)}")
    # Explicit ASCII range check avoids locale-dependent str.isdigit() surprises (e.g., Unicode digits)
    for ch in pin_str:
        if (ord(ch) < ord("0")) or (ord(ch) > ord("9")):
            raise ValueError(f"{name} must contain only ASCII digits '0'..'9'")


# ==============================================================================
# SECTION 3: KEY DERIVATION (HKDF-SHA256)
# ==============================================================================


def hkdf_sha256(ikm: bytes, salt: bytes, info: bytes, length: int) -> bytes:
    """
    Purpose     : Compute RFC 5869 HKDF-SHA256 key material.
    Spec Ref    : Context Sec 3.2; Doc #2 Sec 2.2
    Parameters  :
        ikm    [in] : bytes, non-empty Input Keying Material.
        salt   [in] : bytes, optional salt (empty bytes treated as RFC 5869 zero-salt).
        info   [in] : bytes, application/domain separation context label.
        length [in] : int, output key length in bytes, in [1, 255 * 32].
    Returns     : bytes, exactly `length` derived key bytes.
    Raises      : TypeError / ValueError on invalid types or out-of-range length.
    """
    if (not isinstance(ikm, bytes)) or (len(ikm) == 0):
        raise ValueError("HKDF IKM must be non-empty bytes")
    if not isinstance(salt, bytes):
        raise TypeError("HKDF salt must be bytes")
    if not isinstance(info, bytes):
        raise TypeError("HKDF info must be bytes")
    if (length <= 0) or (length > (255 * 32)):
        raise ValueError(f"HKDF output length out of bounds: {length}")

    return HKDF(
        algorithm=hashes.SHA256(),
        length=length,
        salt=salt if len(salt) > 0 else None,
        info=info,
    ).derive(ikm)


def derive_keys(master_seed: bytes, device_id: int) -> KeySet:
    """
    Purpose     : Derive the 3 domain-separated keys (K_ENC, K_MAC, K_PIN) from Master_Seed.
    Spec Ref    : Context Sec 3.2; Doc #2 Sec 2.2
    Parameters  :
        master_seed [in] : bytes (32B), root TRNG secret shared during BLE provisioning.
        device_id   [in] : int (uint32), lock identifier encoded Big-Endian as HKDF salt.
    Returns     : KeySet containing K_ENC (16B), K_MAC (32B), and K_PIN (32B).
    Raises      : TypeError / ValueError if `master_seed` != 32B or `device_id` invalid.
    Security    : Salt MUST be uint32_BE(device_id) so distinct locks derive isolated keys
                  even if seeds were tested with identical inputs.
    """
    _require_bytes(master_seed, KEY_SIZE_32B, "master_seed")
    _require_u32(device_id, "device_id")

    # Cryptographic salt uses Big-Endian (Network Byte Order) per frozen contract
    salt_be = struct.pack(">I", device_id)

    k_enc = hkdf_sha256(master_seed, salt_be, HKDF_INFO_BLE_ENC, KEY_SIZE_16B)
    k_mac = hkdf_sha256(master_seed, salt_be, HKDF_INFO_BLE_MAC, KEY_SIZE_32B)
    k_pin = hkdf_sha256(master_seed, salt_be, HKDF_INFO_PIN_FEISTEL, KEY_SIZE_32B)

    return KeySet(device_id=device_id, k_enc=k_enc, k_mac=k_mac, k_pin=k_pin)


# ==============================================================================
# SECTION 4: BLE v1.0 ENCRYPT-THEN-MAC, BINARY FRAMING & FALLBACK CHUNKING
# ==============================================================================


def aes_128_cbc_encrypt(key: bytes, iv: bytes, plaintext: bytes) -> bytes:
    """
    Purpose     : Encrypt arbitrary-length plaintext with AES-128-CBC and PKCS#7 padding.
    Spec Ref    : Doc #2 Sec 2.2
    Parameters  :
        key       [in] : bytes (16B), AES-128 encryption key (`K_ENC`).
        iv        [in] : bytes (16B), random initialization vector for CBC chaining.
        plaintext [in] : bytes, unpadded payload bytes (0 or more bytes).
    Returns     : bytes, ciphertext whose length is a positive multiple of 16 bytes.
    Raises      : TypeError / ValueError on invalid key, IV, or non-bytes plaintext.
    """
    _require_bytes(key, KEY_SIZE_16B, "k_enc")
    _require_bytes(iv, IV_SIZE, "iv")
    if not isinstance(plaintext, bytes):
        raise TypeError("plaintext must be bytes")

    padder = padding.PKCS7(AES_BLOCK_BITS).padder()
    padded_pt = padder.update(plaintext) + padder.finalize()

    cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
    encryptor = cipher.encryptor()
    return encryptor.update(padded_pt) + encryptor.finalize()


def aes_128_cbc_decrypt(key: bytes, iv: bytes, ciphertext: bytes) -> bytes:
    """
    Purpose     : Decrypt AES-128-CBC ciphertext and strip PKCS#7 padding.
    Spec Ref    : Doc #2 Sec 2.2
    Parameters  :
        key        [in] : bytes (16B), AES-128 key (`K_ENC`).
        iv         [in] : bytes (16B), initialization vector from frame.
        ciphertext [in] : bytes (>= 16B, multiple of 16B), authenticated ciphertext.
    Returns     : bytes, unpadded plaintext payload.
    Raises      : ValueError on invalid ciphertext length or malformed PKCS#7 padding.
    Security    : CALLER MUST VERIFY HMAC TAG BEFORE CALLING THIS FUNCTION (EtM).
    """
    _require_bytes(key, KEY_SIZE_16B, "k_enc")
    _require_bytes(iv, IV_SIZE, "iv")
    if (not isinstance(ciphertext, bytes)) or (len(ciphertext) < AES_BLOCK_SIZE):
        raise ValueError("ciphertext must be at least 16 bytes")
    if (len(ciphertext) % AES_BLOCK_SIZE) != 0:
        raise ValueError("ciphertext length must be a multiple of 16 bytes")

    cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
    decryptor = cipher.decryptor()
    padded_pt = decryptor.update(ciphertext) + decryptor.finalize()

    unpadder = padding.PKCS7(AES_BLOCK_BITS).unpadder()
    return unpadder.update(padded_pt) + unpadder.finalize()


def compute_ble_hmac_tag(
    k_mac: bytes,
    header: bytes,
    nonce: bytes,
    iv: bytes,
    ciphertext: bytes,
) -> bytes:
    """
    Purpose     : Compute 16-byte truncated HMAC-SHA256 authentication tag for BLE frame.
    Formula     : HMAC-SHA256(K_MAC, Header[4B] || Nonce[16B] || IV[16B] || CT)[:16]
    Spec Ref    : Doc #2 Sec 2.2
    Parameters  :
        k_mac      [in] : bytes (32B), HMAC-SHA256 key (`K_MAC`).
        header     [in] : bytes (4B), BLE common header [Ver, Opcode, Flags, PayloadLen].
        nonce      [in] : bytes (16B), single-use session challenge Nonce.
        iv         [in] : bytes (16B), AES-CBC initialization vector.
        ciphertext [in] : bytes (multiple of 16B), encrypted payload bytes.
    Returns     : bytes (16B), truncated authentication tag.
    Raises      : ValueError / TypeError on wrong buffer sizes.
    Security    : Header is covered (including Opcode and FLAG_IS_RESPONSE) to prevent
                  reflection attacks; Nonce is covered to bind frame to one session challenge.
    """
    _require_bytes(k_mac, KEY_SIZE_32B, "k_mac")
    _require_bytes(header, BLE_HEADER_SIZE, "header")
    _require_bytes(nonce, NONCE_SIZE, "nonce")
    _require_bytes(iv, IV_SIZE, "iv")
    if (not isinstance(ciphertext, bytes)) or ((len(ciphertext) % AES_BLOCK_SIZE) != 0):
        raise ValueError("ciphertext must be bytes with length multiple of 16")

    mac_input = header + nonce + iv + ciphertext
    full_mac = hmac.new(k_mac, mac_input, hashlib.sha256).digest()
    return full_mac[:MAC_TAG_SIZE]


def build_plain_frame(opcode: int, flags: int, payload: bytes) -> bytes:
    """
    Purpose     : Construct an unencrypted Mode A BLE frame (Header || Plaintext).
    Spec Ref    : Doc #2 Sec 2.1, 2.2 (allowed ONLY for PROVISION_INIT/SEED, HELLO, NONCE, early ERR).
    Parameters  :
        opcode  [in] : int (uint8), command or response opcode.
        flags   [in] : int (uint8), flag bitmask (FLAG_ENCRYPTED must be 0, bits 3..7 must be 0).
        payload [in] : bytes (len <= 255), unencrypted Little-Endian payload bytes.
    Returns     : bytes, 4-byte Header concatenated with `payload`.
    Raises      : ValueError / TypeError if FLAG_ENCRYPTED is set or bounds are violated.
    """
    _require_u8(opcode, "opcode")
    _require_u8(flags, "flags")
    if (flags & FLAG_ENCRYPTED) != 0:
        raise ValueError("build_plain_frame cannot set FLAG_ENCRYPTED")
    if (flags & (~FLAG_VALID_MASK & 0xFF)) != 0:
        raise ValueError("Reserved flag bits must be 0")
    if (not isinstance(payload, bytes)) or (len(payload) > 0xFF):
        raise ValueError("payload must be bytes with length <= 255")

    # Header is encoded in Little-Endian / byte order: Version, Opcode, Flags, PayloadLen
    header = struct.pack("<BBBB", PROTO_VERSION, opcode, flags, len(payload))
    return header + payload


def build_encrypted_frame(
    opcode: int,
    flags: int,
    plaintext: bytes,
    keys: KeySet,
    nonce: bytes,
    iv: bytes,
) -> EncryptedFrame:
    """
    Purpose     : Construct a Mode B Encrypt-then-MAC BLE frame:
                  Header[4B] || IV[16B] || Ciphertext[N*16B] || Tag[16B].
    Spec Ref    : Doc #2 Sec 2.2
    Parameters  :
        opcode    [in] : int (uint8), BLE opcode (0x01..0x3F or 0x80..0xFF).
        flags     [in] : int (uint8), flag bitmask (FLAG_ENCRYPTED is forced on; bits 3..7=0).
        plaintext [in] : bytes, Little-Endian command/response payload prior to PKCS#7 padding.
        keys      [in] : KeySet, derived key triple (`k_enc` and `k_mac` used).
        nonce     [in] : bytes (16B), single-use session challenge Nonce.
        iv        [in] : bytes (16B), fresh random CBC initialization vector.
    Returns     : EncryptedFrame dataclass with individual components and full wire bytes.
    Raises      : ValueError / TypeError if flags, lengths, or key buffers are invalid.
    """
    _require_u8(opcode, "opcode")
    _require_u8(flags, "flags")
    if (flags & (~FLAG_VALID_MASK & 0xFF)) != 0:
        raise ValueError("Reserved flag bits must be 0")
    if not isinstance(plaintext, bytes):
        raise TypeError("plaintext must be bytes")
    _require_bytes(nonce, NONCE_SIZE, "nonce")
    _require_bytes(iv, IV_SIZE, "iv")

    flags_eff = flags | FLAG_ENCRYPTED
    ciphertext = aes_128_cbc_encrypt(keys.k_enc, iv, plaintext)

    # PayloadLen in Header is 1 byte (uint8) and represents Ciphertext length
    if len(ciphertext) > 0xFF:
        raise ValueError(f"Ciphertext exceeds 1-byte Header PayloadLen: {len(ciphertext)}")

    header = struct.pack("<BBBB", PROTO_VERSION, opcode, flags_eff, len(ciphertext))
    tag = compute_ble_hmac_tag(keys.k_mac, header, nonce, iv, ciphertext)
    full_frame = header + iv + ciphertext + tag

    return EncryptedFrame(
        header=header,
        iv=iv,
        plaintext=plaintext,
        ciphertext=ciphertext,
        tag=tag,
        full_frame=full_frame,
    )


def verify_and_decrypt_frame(
    frame: bytes,
    keys: KeySet,
    nonce: bytes,
) -> tuple[int, int, bytes]:
    """
    Purpose     : Authenticate and decrypt a Mode B BLE frame (Verify-then-Decrypt).
    Spec Ref    : Doc #2 Sec 2.2 (mandatory 5-step verification order)
    Parameters  :
        frame [in] : bytes (52..256B), raw Mode B frame received from RX_CMD or TX_RESP.
        keys  [in] : KeySet, derived key triple (`k_mac` verifies Tag, `k_enc` decrypts).
        nonce [in] : bytes (16B), expected single-use session challenge Nonce.
    Returns     : tuple[int, int, bytes], `(opcode, flags, plaintext)` upon success.
    Raises      : ValueError("ERR_INVALID_FRAME: ...") on structural/header violations;
                  ValueError("ERR_HMAC_FAILED") if Tag verification fails.
    Security    : Uses hmac.compare_digest() for constant-time Tag verification to prevent
                  timing side-channels and padding-oracle attacks BEFORE decrypting AES.
    """
    if not isinstance(frame, bytes):
        raise TypeError("frame must be bytes")
    _require_bytes(nonce, NONCE_SIZE, "nonce")

    # Minimum Mode B size: Header(4) + IV(16) + 1 AES block(16) + Tag(16) = 52 bytes
    min_frame_len = BLE_HEADER_SIZE + IV_SIZE + AES_BLOCK_SIZE + MAC_TAG_SIZE
    if len(frame) < min_frame_len:
        raise ValueError("ERR_INVALID_FRAME: frame shorter than 52 bytes")
    if len(frame) > BLE_MAX_FRAME_SIZE:
        raise ValueError("ERR_INVALID_FRAME: frame exceeds 256 bytes")

    ver, opcode, flags, payload_len = struct.unpack("<BBBB", frame[:BLE_HEADER_SIZE])
    if ver != PROTO_VERSION:
        raise ValueError(f"ERR_INVALID_FRAME: unsupported version {ver}")
    if (flags & FLAG_ENCRYPTED) == 0:
        raise ValueError("ERR_INVALID_FRAME: FLAG_ENCRYPTED not set")
    if (flags & (~FLAG_VALID_MASK & 0xFF)) != 0:
        raise ValueError("ERR_INVALID_FRAME: non-zero reserved flag bits")
    if (payload_len < AES_BLOCK_SIZE) or ((payload_len % AES_BLOCK_SIZE) != 0):
        raise ValueError("ERR_INVALID_FRAME: invalid AES ciphertext length")

    expected_total_len = BLE_HEADER_SIZE + IV_SIZE + payload_len + MAC_TAG_SIZE
    if len(frame) != expected_total_len:
        raise ValueError("ERR_INVALID_FRAME: total frame length mismatch")

    # Slice frame fields strictly within validated bounds
    header = frame[0:BLE_HEADER_SIZE]
    iv_start = BLE_HEADER_SIZE
    iv_end = iv_start + IV_SIZE
    ct_end = iv_end + payload_len

    iv = frame[iv_start:iv_end]
    ciphertext = frame[iv_end:ct_end]
    rx_tag = frame[ct_end : ct_end + MAC_TAG_SIZE]

    # Step 3: Constant-time HMAC verification BEFORE touching AES-CBC decryption
    expected_tag = compute_ble_hmac_tag(keys.k_mac, header, nonce, iv, ciphertext)
    if not hmac.compare_digest(rx_tag, expected_tag):
        raise ValueError("ERR_HMAC_FAILED")

    # Step 5: Tag authenticated; safe to decrypt and strip PKCS#7 padding
    plaintext = aes_128_cbc_decrypt(keys.k_enc, iv, ciphertext)
    return opcode, flags, plaintext


def chunk_ble_frame(frame: bytes, mtu: int = 23) -> list[bytes]:
    """
    Purpose     : Apply 2-byte Fallback Chunking when negotiated MTU < len(frame) + 3.
    Spec Ref    : Doc #2 Sec 4.4
    Parameters  :
        frame [in] : bytes (non-empty), complete binary BLE frame to transmit.
        mtu   [in] : int (>= 6, default 23), negotiated ATT MTU in bytes.
    Returns     : list[bytes], `[frame]` unchunked if `mtu >= len(frame) + 3` (0B overhead),
                  otherwise N chunks prefixed with `[ChunkIdx(1B) | TotalChunks(1B)]`
                  where each chunk payload slice has at most `mtu - 5` bytes.
    Raises      : ValueError if `frame` is empty, `mtu < 6`, or chunk count > 255.
    """
    if (not isinstance(frame, bytes)) or (len(frame) == 0):
        raise ValueError("frame must be non-empty bytes")
    if isinstance(mtu, bool) or (not isinstance(mtu, int)) or (mtu < 6):
        raise ValueError(f"mtu must be an integer >= 6, got {mtu}")

    # Fast path: single-packet transfer with zero chunking overhead when MTU fits ATT payload
    if mtu >= (len(frame) + ATT_NOTIFY_OVERHEAD):
        return [frame]

    max_slice = mtu - (ATT_NOTIFY_OVERHEAD + CHUNK_SUBHEADER_SIZE)
    slices = [frame[offset : offset + max_slice] for offset in range(0, len(frame), max_slice)]
    total_chunks = len(slices)
    if total_chunks > 0xFF:
        raise ValueError("Total chunk count exceeds uint8")

    return [
        struct.pack("<BB", idx, total_chunks) + sl
        for idx, sl in enumerate(slices)
    ]


def reassemble_ble_chunks(chunks: list[bytes]) -> bytes:
    """
    Purpose     : Reassemble 2-byte Fallback Chunks back into a complete BLE frame.
    Spec Ref    : Doc #2 Sec 4.4
    Parameters  :
        chunks [in] : list[bytes], ordered chunks `[ChunkIdx(1B) | TotalChunks(1B) | Slice]`.
    Returns     : bytes, reconstructed complete BLE frame (length <= 256B).
    Raises      : ValueError on empty input, header mismatch, out-of-order chunk,
                  missing chunk, or buffer overflow (> BLE_MAX_FRAME_SIZE).
    """
    if (not isinstance(chunks, list)) or (len(chunks) == 0):
        raise ValueError("chunks must be a non-empty list")

    first = chunks[0]
    if (not isinstance(first, bytes)) or (len(first) < (CHUNK_SUBHEADER_SIZE + 1)):
        raise ValueError("Each chunk must contain 2-byte sub-header and >= 1 data byte")

    _, total_chunks = struct.unpack("<BB", first[:CHUNK_SUBHEADER_SIZE])
    if (total_chunks == 0) or (len(chunks) != total_chunks):
        raise ValueError(f"Expected {total_chunks} chunks, received {len(chunks)}")

    reassembled = bytearray()
    for expected_idx, chunk in enumerate(chunks):
        if (not isinstance(chunk, bytes)) or (len(chunk) < (CHUNK_SUBHEADER_SIZE + 1)):
            raise ValueError(f"Invalid chunk at index {expected_idx}")
        idx, total = struct.unpack("<BB", chunk[:CHUNK_SUBHEADER_SIZE])
        if (idx != expected_idx) or (total != total_chunks):
            raise ValueError(
                f"Chunk sequence mismatch: got ({idx}/{total}), expected ({expected_idx}/{total_chunks})"
            )
        if (len(reassembled) + (len(chunk) - CHUNK_SUBHEADER_SIZE)) > BLE_MAX_FRAME_SIZE:
            raise ValueError("Reassembled frame exceeds BLE_MAX_FRAME_SIZE")
        reassembled.extend(chunk[CHUNK_SUBHEADER_SIZE:])

    return bytes(reassembled)


# ------------------------------------------------------------------------------
# BLE Payload Packing Helpers (All Little-Endian '<' per Frozen Spec)
# ------------------------------------------------------------------------------


def pack_provision_seed_payload(
    master_seed: bytes,
    confirm_nonce: bytes,
    device_id: int,
) -> bytes:
    """
    Purpose     : Pack RESP_PROVISION_SEED (0x81) 52-byte Little-Endian payload.
    Wire Layout : master_seed(32B) || confirm_nonce(16B) || device_id(uint32_LE)
    Parameters  :
        master_seed   [in] : bytes (32B), TRNG-generated Master_Seed.
        confirm_nonce [in] : bytes (16B), challenge Nonce for CMD_PROVISION_CONFIRM.
        device_id     [in] : int (uint32), lock device ID packed Little-Endian.
    Returns     : bytes (52B), serialized payload.
    Raises      : TypeError / ValueError on invalid lengths or out-of-range device_id.
    """
    _require_bytes(master_seed, KEY_SIZE_32B, "master_seed")
    _require_bytes(confirm_nonce, NONCE_SIZE, "confirm_nonce")
    _require_u32(device_id, "device_id")
    return master_seed + confirm_nonce + struct.pack("<I", device_id)


def pack_provision_confirm_payload(confirm_magic: int = PROVISION_CONFIRM_MAGIC) -> bytes:
    """
    Purpose     : Pack CMD_PROVISION_CONFIRM (0x02) 4-byte Little-Endian payload.
    Wire Layout : confirm_magic(uint32_LE = 0x4F4B3031)
    Parameters  :
        confirm_magic [in] : int (uint32, default PROVISION_CONFIRM_MAGIC), confirmation magic constant.
    Returns     : bytes (4B), serialized payload.
    Raises      : TypeError / ValueError if `confirm_magic` exceeds uint32.
    """
    _require_u32(confirm_magic, "confirm_magic")
    return struct.pack("<I", confirm_magic)


def pack_resp_nonce_payload(
    nonce: bytes,
    lock_state: int,
    rtc_trusted: int,
    anchor_chain_hash: bytes = GENESIS_CHAIN_HASH,
) -> bytes:
    """
    Purpose     : Pack RESP_NONCE (0x90) 26-byte Little-Endian payload.
    Wire Layout : nonce(16B) || lock_state(uint8) || rtc_trusted(uint8) || anchor_chain_hash(8B)
    Parameters  :
        nonce             [in] : bytes (16B), freshly generated single-use session Nonce.
        lock_state        [in] : int (uint8), 0x00=locked, 0x01=unlocked.
        rtc_trusted       [in] : int (uint8), 0x01=trusted, 0x00=tampered.
        anchor_chain_hash [in] : bytes (8B, default 8x0x00), current ring-buffer anchor hash.
    Returns     : bytes (26B), serialized payload.
    Raises      : TypeError / ValueError on invalid Nonce/anchor length or uint8 range.
    """
    _require_bytes(nonce, NONCE_SIZE, "nonce")
    _require_u8(lock_state, "lock_state")
    _require_u8(rtc_trusted, "rtc_trusted")
    _require_bytes(anchor_chain_hash, CHAIN_HASH_SIZE, "anchor_chain_hash")
    return nonce + struct.pack("<BB", lock_state, rtc_trusted) + anchor_chain_hash


def pack_cmd_unlock_payload(action: int = 0x01, reserved: bytes = b"\x00\x00\x00") -> bytes:
    """
    Purpose     : Pack CMD_UNLOCK (0x20) 4-byte Little-Endian payload.
    Wire Layout : action(uint8) || reserved(3B)
    Parameters  :
        action   [in] : int (uint8, default 0x01), unlock action selector (0x01=Unlock).
        reserved [in] : bytes (3B, default 3x0x00), reserved trailing bytes.
    Returns     : bytes (4B), serialized payload.
    Raises      : TypeError / ValueError on out-of-range integer or invalid reserved length.
    """
    _require_u8(action, "action")
    _require_bytes(reserved, 3, "reserved")
    return struct.pack("<B", action) + reserved


def pack_cmd_sync_time_payload(epoch_utc: int, tz_offset_min: int = 0) -> bytes:
    """
    Purpose     : Pack CMD_SYNC_TIME (0x21) 6-byte Little-Endian payload.
    Wire Layout : epoch_utc(uint32_LE) || tz_offset_min(int16_LE)
    Parameters  :
        epoch_utc     [in] : int (uint32), authoritative Unix UTC time in seconds.
        tz_offset_min [in] : int (int16 in [-720, 840], default 0), display timezone offset.
    Returns     : bytes (6B), serialized payload.
    Raises      : TypeError / ValueError if `epoch_utc` or `tz_offset_min` out of range.
    """
    _require_u32(epoch_utc, "epoch_utc")
    if isinstance(tz_offset_min, bool) or (not isinstance(tz_offset_min, int)):
        raise TypeError("tz_offset_min must be int")
    if (tz_offset_min < -720) or (tz_offset_min > 840):
        raise ValueError(f"tz_offset_min out of UTC range [-720, 840]: {tz_offset_min}")
    return struct.pack("<Ih", epoch_utc, tz_offset_min)


def pack_cmd_get_logs_payload(start_idx: int, max_count: int = LOGS_PER_PAGE) -> bytes:
    """
    Purpose     : Pack CMD_GET_LOGS (0x22) 3-byte Little-Endian payload.
    Wire Layout : start_idx(uint16_LE) || max_count(uint8)
    Parameters  :
        start_idx [in] : int (uint16), 0-based starting record index in Audit Log.
        max_count [in] : int (uint8 in [1, 6], default 6), max records requested per page.
    Returns     : bytes (3B), serialized payload.
    Raises      : TypeError / ValueError if `start_idx` > 0xFFFF or `max_count` not in [1, 6].
    """
    _require_u16(start_idx, "start_idx")
    _require_u8(max_count, "max_count")
    if (max_count == 0) or (max_count > LOGS_PER_PAGE):
        raise ValueError(f"max_count must be in [1, {LOGS_PER_PAGE}], got {max_count}")
    return struct.pack("<HB", start_idx, max_count)


def pack_resp_logs_page_payload(
    total_logs: int,
    start_idx: int,
    records: list[bytes],
    reserved: int = 0,
) -> bytes:
    """
    Purpose     : Pack RESP_LOGS_PAGE (0xA2) Little-Endian payload (`6 + count * 20` bytes).
                  With count == 6: 126B plaintext -> 128B CT -> 164B frame (< 182B MTU).
    Wire Layout : total_logs(u16_LE) || start_idx(u16_LE) || count(u8) || reserved(u8) || records
    Parameters  :
        total_logs [in] : int (uint16), total Audit Log records currently stored on lock.
        start_idx  [in] : int (uint16), 0-based starting index of this page.
        records    [in] : list[bytes], 0..6 serialized 20-byte Audit Log records.
        reserved   [in] : int (uint8, default 0), reserved alignment byte.
    Returns     : bytes (`6 + len(records) * 20` bytes), serialized payload.
    Raises      : TypeError / ValueError if count > 6 or any record != 20 bytes.
    """
    _require_u16(total_logs, "total_logs")
    _require_u16(start_idx, "start_idx")
    _require_u8(reserved, "reserved")
    if (not isinstance(records, list)) or (len(records) > LOGS_PER_PAGE):
        raise ValueError(f"records count must be in [0, {LOGS_PER_PAGE}]")
    for idx, rec in enumerate(records):
        _require_bytes(rec, LOG_RECORD_SIZE, f"records[{idx}]")

    header = struct.pack("<HHBB", total_logs, start_idx, len(records), reserved)
    return header + b"".join(records)


def pack_cmd_change_master_pin_payload(pin_digits: str) -> bytes:
    """
    Purpose     : Pack CMD_CHANGE_MASTER_PIN (0x23) 7-byte Little-Endian payload.
    Wire Layout : pin_len(uint8 = 6) || pin_ascii(6B)
    Parameters  :
        pin_digits [in] : str, exactly 6 ASCII digits '0'..'9'.
    Returns     : bytes (7B), serialized payload.
    Raises      : TypeError / ValueError if `pin_digits` is not 6 ASCII digits.
    """
    _validate_ascii_digits(pin_digits, MASTER_PIN_LEN, "master_pin")
    return struct.pack("<B", MASTER_PIN_LEN) + pin_digits.encode("ascii")


def pack_cmd_blacklist_pin_payload(pin_hash_8b: bytes, expire_hour_utc: int) -> bytes:
    """
    Purpose     : Pack CMD_BLACKLIST_PIN (0x24) 12-byte Little-Endian payload.
    Wire Layout : pin_hash(8B) || expire_hour_utc(uint32_LE)
    Parameters  :
        pin_hash_8b     [in] : bytes (8B), SHA-256(K_PIN || ASCII(PIN))[:8].
        expire_hour_utc [in] : int (uint32), UTC hour after which blacklist entry expires.
    Returns     : bytes (12B), serialized payload.
    Raises      : TypeError / ValueError on invalid hash length or uint32 overflow.
    """
    _require_bytes(pin_hash_8b, PIN_HASH_SIZE, "pin_hash_8b")
    _require_u32(expire_hour_utc, "expire_hour_utc")
    return pin_hash_8b + struct.pack("<I", expire_hour_utc)


def pack_cmd_unpair_payload(confirm_magic: int = UNPAIR_MAGIC) -> bytes:
    """
    Purpose     : Pack CMD_UNPAIR (0x30) 4-byte Little-Endian payload.
    Wire Layout : confirm_magic(uint32_LE = 0x554E5052 "UNPR")
    Parameters  :
        confirm_magic [in] : int (uint32, default UNPAIR_MAGIC), confirmation magic constant.
    Returns     : bytes (4B), serialized payload.
    Raises      : TypeError / ValueError if `confirm_magic` is outside uint32 range.
    """
    _require_u32(confirm_magic, "confirm_magic")
    return struct.pack("<I", confirm_magic)


def pack_resp_ok_payload(
    ref_opcode: int,
    lock_state: int,
    batt_mv: int,
    epoch_utc: int,
) -> bytes:
    """
    Purpose     : Pack RESP_OK (0x80) 8-byte Little-Endian payload.
    Wire Layout : ref_opcode(u8) || lock_state(u8) || batt_mv(u16_LE) || epoch_utc(u32_LE)
    Parameters  :
        ref_opcode [in] : int (uint8), opcode of the command being acknowledged.
        lock_state [in] : int (uint8), current bolt state (0x00=locked, 0x01=unlocked).
        batt_mv    [in] : int (uint16), battery voltage in millivolts (Little-Endian).
        epoch_utc  [in] : int (uint32), current DS3231 Unix UTC epoch in seconds.
    Returns     : bytes (8B), serialized payload.
    Raises      : TypeError / ValueError if any integer field exceeds its bit width.
    """
    _require_u8(ref_opcode, "ref_opcode")
    _require_u8(lock_state, "lock_state")
    _require_u16(batt_mv, "batt_mv")
    _require_u32(epoch_utc, "epoch_utc")
    return struct.pack("<BBHI", ref_opcode, lock_state, batt_mv, epoch_utc)


# ==============================================================================
# SECTION 5: OFFLINE TIME-PIN — TWEAK-STARTHOUR FEISTEL 30-BIT CYCLE-WALKING
# ==============================================================================


def derive_pin_session_key(k_pin: bytes, device_id: int, start_hour_utc: int) -> bytes:
    """
    Purpose     : Derive the per-StartHour session key K_T for Tweak-StartHour Feistel.
    Formula     : K_T = HMAC-SHA256(K_PIN, "PIN_TWEAK" || uint32_BE(device_id) || uint32_BE(T))
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.2 Step 2
    Parameters  :
        k_pin          [in] : bytes (32B), root Offline Time-PIN key from HKDF-SHA256.
        device_id      [in] : int (uint32), lock identifier encoded Big-Endian.
        start_hour_utc [in] : int (uint32), floor(UnixTime_start / 3600) encoded Big-Endian.
    Returns     : bytes (32B), independent session key K_T bound to (device_id, T).
    Raises      : TypeError / ValueError on invalid key length or uint32 bounds.
    Security    : Domain separator "PIN_TWEAK" prevents collision with "AUTH" or "F".
    """
    _require_bytes(k_pin, KEY_SIZE_32B, "k_pin")
    _require_u32(device_id, "device_id")
    _require_u32(start_hour_utc, "start_hour_utc")

    msg = b"PIN_TWEAK" + struct.pack(">II", device_id, start_hour_utc)
    return hmac.new(k_pin, msg, hashlib.sha256).digest()


def compute_pin_auth_tag(k_t: bytes, duration_hours: int, pin_type: int) -> int:
    """
    Purpose     : Compute the 17-bit AuthTag bound to session key K_T and policy (d, type).
    Formula     : H_auth = HMAC-SHA256(K_T, "AUTH" || uint16_BE(d) || uint8(type))
                  AuthTag = ((H_auth[0] << 16) | (H_auth[1] << 8) | H_auth[2]) & 0x1FFFF
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.2 Step 3 (V = 1 configuration)
    Parameters  :
        k_t            [in] : bytes (32B), per-StartHour tweak session key.
        duration_hours [in] : int (uint16), duration in hours (1..672 or 0) encoded Big-Endian.
        pin_type       [in] : int (uint8), PIN policy type (0=Duration, 1=One-time, 2=Permanent).
    Returns     : int, 17-bit unsigned AuthTag in [0, 0x1FFFF].
    Raises      : TypeError / ValueError on invalid `k_t` or out-of-range integers.
    """
    _require_bytes(k_t, KEY_SIZE_32B, "k_t")
    _require_u16(duration_hours, "duration_hours")
    _require_u8(pin_type, "pin_type")

    msg = b"AUTH" + struct.pack(">HB", duration_hours, pin_type)
    h_auth = hmac.new(k_t, msg, hashlib.sha256).digest()

    # Extract lower 17 bits from first 3 bytes per SPEC v1.0
    raw_24 = (h_auth[0] << 16) | (h_auth[1] << 8) | h_auth[2]
    return raw_24 & AUTH_TAG_MASK


def pack_pin_plaintext(duration_hours: int, pin_type: int, auth_tag: int) -> int:
    """
    Purpose     : Pack (0, d, type, AuthTag) into the 30-bit Feistel plaintext P.
    Bit Layout  : [29: pad=0 (1b)] [28..19: d (10b)] [18..17: type (2b)] [16..0: AuthTag (17b)]
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.2 Step 3
    Parameters  :
        duration_hours [in] : int in [0, 1023], 10-bit duration field.
        pin_type       [in] : int in {0, 1, 2}, 2-bit PIN type field.
        auth_tag       [in] : int in [0, 0x1FFFF], 17-bit authentication tag.
    Returns     : int, packed 30-bit integer with bit 29 fixed to 0.
    Raises      : ValueError if any field exceeds its bit width or `pin_type` is invalid.
    """
    if (duration_hours < 0) or (duration_hours > DURATION_MASK):
        raise ValueError(f"duration_hours out of 10-bit range: {duration_hours}")
    if pin_type not in (PIN_TYPE_DURATION, PIN_TYPE_ONETIME, PIN_TYPE_PERMANENT):
        raise ValueError(f"Invalid pin_type: {pin_type}")
    if (auth_tag < 0) or (auth_tag > AUTH_TAG_MASK):
        raise ValueError(f"auth_tag out of 17-bit range: {auth_tag}")

    return (
        ((duration_hours & DURATION_MASK) << 19)
        | ((pin_type & PIN_TYPE_MASK) << 17)
        | (auth_tag & AUTH_TAG_MASK)
    )


def unpack_pin_plaintext(plaintext_30bit: int) -> tuple[int, int, int, int]:
    """
    Purpose     : Unpack a 30-bit integer into (pad_bit29, duration_hours, pin_type, auth_tag).
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.2 Step 3
    Parameters  :
        plaintext_30bit [in] : int in [0, (1 << 30) - 1], 30-bit decrypted Feistel block.
    Returns     : tuple[int, int, int, int], `(pad_bit29, duration_hours, pin_type, auth_tag)`.
    Raises      : ValueError if `plaintext_30bit` is outside 30-bit unsigned range.
    """
    if (plaintext_30bit < 0) or (plaintext_30bit >= (1 << FEISTEL_BLOCK_BITS)):
        raise ValueError(f"plaintext_30bit out of 30-bit range: {plaintext_30bit}")

    pad_bit29 = (plaintext_30bit >> 29) & 0x01
    duration_hours = (plaintext_30bit >> 19) & DURATION_MASK
    pin_type = (plaintext_30bit >> 17) & PIN_TYPE_MASK
    auth_tag = plaintext_30bit & AUTH_TAG_MASK
    return pad_bit29, duration_hours, pin_type, auth_tag


def _feistel_round_mask(k_t: bytes, round_idx: int, half_val: int) -> int:
    """
    Purpose     : Compute the 15-bit Feistel round mask F(K_T, i, half_val).
    Formula     : H = HMAC-SHA256(K_T, "F" || uint8(i) || uint16_BE(half_val))
                  mask = ((H[0] << 8) | H[1]) & 0x7FFF
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.2 Step 4
    Parameters  :
        k_t       [in] : bytes (32B), per-StartHour tweak session key.
        round_idx [in] : int in [0, 5], Feistel round index encoded as uint8.
        half_val  [in] : int (15-bit), active L or R branch encoded as uint16_BE.
    Returns     : int, 15-bit pseudo-random mask in [0, 0x7FFF].
    """
    msg = b"F" + struct.pack(">BH", round_idx, half_val & FEISTEL_HALF_MASK)
    digest = hmac.new(k_t, msg, hashlib.sha256).digest()
    return ((digest[0] << 8) | digest[1]) & FEISTEL_HALF_MASK


def feistel_30bit_encrypt_block(k_t: bytes, x30: int) -> int:
    """
    Purpose     : Run one 6-round balanced alternating 30-bit Feistel permutation (forward).
    Spec Ref    : Context Sec 3.5:
                  - Even rounds (i = 0, 2, 4): L ^= F(i, R)
                  - Odd  rounds (i = 1, 3, 5): R ^= F(i, L)
                  Note: Algebraically identical to 6 rounds of swap-Feistel (Doc #4 Sec 2.2)
                  because 6 is even.
    Parameters  :
        k_t [in] : bytes (32B), per-StartHour tweak session key.
        x30 [in] : int in [0, (1 << 30) - 1], 30-bit input block.
    Returns     : int in [0, (1 << 30) - 1], 30-bit permuted ciphertext block.
    Raises      : TypeError / ValueError if `k_t` != 32B or `x30` exceeds 30 bits.
    """
    _require_bytes(k_t, KEY_SIZE_32B, "k_t")
    if (x30 < 0) or (x30 >= (1 << FEISTEL_BLOCK_BITS)):
        raise ValueError(f"x30 out of 30-bit range: {x30}")

    left = (x30 >> FEISTEL_HALF_BITS) & FEISTEL_HALF_MASK
    right = x30 & FEISTEL_HALF_MASK

    for round_idx in range(FEISTEL_ROUNDS):
        if (round_idx % 2) == 0:
            left ^= _feistel_round_mask(k_t, round_idx, right)
        else:
            right ^= _feistel_round_mask(k_t, round_idx, left)

    return ((left & FEISTEL_HALF_MASK) << FEISTEL_HALF_BITS) | (right & FEISTEL_HALF_MASK)


def feistel_30bit_decrypt_block(k_t: bytes, y30: int) -> int:
    """
    Purpose     : Run the exact inverse 6-round balanced alternating 30-bit Feistel permutation.
    Spec Ref    : Context Sec 3.5 (rounds run in reverse i = 5 -> 0).
    Parameters  :
        k_t [in] : bytes (32B), per-StartHour tweak session key.
        y30 [in] : int in [0, (1 << 30) - 1], 30-bit ciphertext block.
    Returns     : int in [0, (1 << 30) - 1], 30-bit recovered plaintext block.
    Raises      : TypeError / ValueError if `k_t` != 32B or `y30` exceeds 30 bits.
    """
    _require_bytes(k_t, KEY_SIZE_32B, "k_t")
    if (y30 < 0) or (y30 >= (1 << FEISTEL_BLOCK_BITS)):
        raise ValueError(f"y30 out of 30-bit range: {y30}")

    left = (y30 >> FEISTEL_HALF_BITS) & FEISTEL_HALF_MASK
    right = y30 & FEISTEL_HALF_MASK

    for round_idx in range(FEISTEL_ROUNDS - 1, -1, -1):
        if (round_idx % 2) == 0:
            left ^= _feistel_round_mask(k_t, round_idx, right)
        else:
            right ^= _feistel_round_mask(k_t, round_idx, left)

    return ((left & FEISTEL_HALF_MASK) << FEISTEL_HALF_BITS) | (right & FEISTEL_HALF_MASK)


def compute_pin_hash_8b(k_pin: bytes, pin_code: str) -> bytes:
    """
    Purpose     : Compute the 8-byte non-reversible storage hash of a 9-digit PIN.
    Formula     : SHA-256(K_PIN || uint32_BE(C))[:8]
    Spec Ref    : SPEC v1.0 Sec 2.3; Doc #4 Sec 2.3
    Parameters  :
        k_pin    [in] : bytes (32B), root Offline Time-PIN key.
        pin_code [in] : str, 9 ASCII digit characters '0'..'9'.
    Returns     : bytes (8B), truncated SHA-256 lookup hash for W/U/B tables.
    Raises      : TypeError / ValueError if `k_pin` != 32B or `pin_code` != 9 ASCII digits.
    Security    : Flash NVS stores only PinHash_8B, never plaintext PIN digits.
    """
    _require_bytes(k_pin, KEY_SIZE_32B, "k_pin")
    _validate_ascii_digits(pin_code, PIN_DIGITS_LEN, "pin_code")
    pin_be = struct.pack(">I", int(pin_code, 10))
    return hashlib.sha256(k_pin + pin_be).digest()[:PIN_HASH_SIZE]


def _validate_pin_policy(duration_hours: int, pin_type: int) -> None:
    """
    Purpose     : Validate frozen (duration_hours, pin_type) policy constraints.
    Parameters  :
        duration_hours [in] : int, valid hours (1..672 for Duration; 0 for One-time/Permanent).
        pin_type       [in] : int, policy type (0=Duration, 1=One-time, 2=Permanent).
    Returns     : None.
    Raises      : ValueError if policy combination is outside frozen limits.
    """
    if pin_type == PIN_TYPE_DURATION:
        if (duration_hours < DURATION_MIN_HOURS) or (duration_hours > DURATION_MAX_HOURS):
            raise ValueError(
                f"Duration PIN requires hours in [{DURATION_MIN_HOURS}, {DURATION_MAX_HOURS}], "
                f"got {duration_hours}"
            )
    elif pin_type in (PIN_TYPE_ONETIME, PIN_TYPE_PERMANENT):
        if duration_hours != 0:
            raise ValueError(f"One-time/Permanent PIN requires duration_hours == 0, got {duration_hours}")
    else:
        raise ValueError(f"Invalid pin_type: {pin_type}")


def generate_offline_pin(
    k_pin: bytes,
    device_id: int,
    start_hour_utc: int,
    duration_hours: int,
    pin_type: int,
    max_steps: int = MAX_CYCLE_WALK_STEPS,
) -> GeneratedPinResult:
    """
    Purpose     : Generate a 9-digit Offline Time-PIN using Tweak-StartHour Feistel 30-bit
                  with Cycle-Walking over [0, 999,999,999].
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.2
    Parameters  :
        k_pin          [in] : bytes (32B), root Offline Time-PIN key.
        device_id      [in] : int (uint32), target lock device ID.
        start_hour_utc [in] : int (uint32), floor(UnixTime_start / 3600).
        duration_hours [in] : int, hours in [1, 672] for Duration; 0 for One-time/Permanent.
        pin_type       [in] : int in {0, 1, 2}, PIN policy type.
        max_steps      [in] : int in [1, 64] (default 64), MISRA bounded-loop limit.
    Returns     : GeneratedPinResult containing 9-digit zero-padded PIN and trace metadata.
    Raises      : TypeError / ValueError on invalid arguments;
                  RuntimeError if Cycle-Walking exceeds `max_steps` (bounded loop).
    """
    _require_bytes(k_pin, KEY_SIZE_32B, "k_pin")
    _require_u32(device_id, "device_id")
    _require_u32(start_hour_utc, "start_hour_utc")
    _validate_pin_policy(duration_hours, pin_type)
    if (max_steps < 1) or (max_steps > MAX_CYCLE_WALK_STEPS):
        raise ValueError(f"max_steps must be in [1, {MAX_CYCLE_WALK_STEPS}]")

    k_t = derive_pin_session_key(k_pin, device_id, start_hour_utc)
    auth_tag = compute_pin_auth_tag(k_t, duration_hours, pin_type)
    p30 = pack_pin_plaintext(duration_hours, pin_type, auth_tag)

    # Bounded Cycle-Walking loop (MISRA Rule 17.2 / bounded loop invariant)
    candidate = p30
    intermediates: list[int] = []
    accepted = False
    for _step in range(max_steps):
        candidate = feistel_30bit_encrypt_block(k_t, candidate)
        intermediates.append(candidate)
        if candidate < PIN_DOMAIN_LIMIT:
            accepted = True
            break

    if not accepted:
        raise RuntimeError(f"Cycle-Walking exceeded MAX_CYCLE_WALK_STEPS={max_steps}")

    pin_code = f"{candidate:09d}"
    pin_hash_8b = compute_pin_hash_8b(k_pin, pin_code)

    if pin_type == PIN_TYPE_DURATION:
        end_hour_utc = start_hour_utc + duration_hours
    elif pin_type == PIN_TYPE_ONETIME:
        end_hour_utc = start_hour_utc + ACTIVATION_WINDOW_HOURS
    else:
        end_hour_utc = PERMANENT_END_HOUR_UTC

    return GeneratedPinResult(
        pin_code=pin_code,
        pin_int=candidate,
        pin_hash_8b=pin_hash_8b,
        start_hour_utc=start_hour_utc,
        duration_hours=duration_hours,
        pin_type=pin_type,
        end_hour_utc=end_hour_utc,
        k_t=k_t,
        auth_tag=auth_tag,
        plaintext_30bit=p30,
        cycle_walk_steps=len(intermediates),
        intermediate_values=tuple(intermediates),
    )


def decrypt_and_verify_offline_pin_at_hour(
    k_pin: bytes,
    device_id: int,
    pin_code: str,
    candidate_start_hour_utc: int,
    now_hour_utc: int,
    max_steps: int = MAX_CYCLE_WALK_STEPS,
) -> DecodedPinResult | None:
    """
    Purpose     : Attempt inverse Cycle-Walking & 3-condition verification for one StartHour T.
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.3 Phase 2
    Parameters  :
        k_pin                    [in] : bytes (32B), root Offline Time-PIN key.
        device_id                [in] : int (uint32), lock device ID.
        pin_code                 [in] : str, 9 ASCII digit characters entered by user.
        candidate_start_hour_utc [in] : int (uint32), trial StartHour T = now_hour - delta.
        now_hour_utc             [in] : int (uint32), current UTC hour floor(now_sec / 3600).
        max_steps                [in] : int in [1, 64] (default 64), bounded-loop cap.
    Returns     :
        - DecodedPinResult(status="OK", ...) if all 3 conditions pass (including delta < d)
        - DecodedPinResult(status="PIN_EXPIRED", ...) if AuthTag & domain pass, but Duration
          PIN was entered after expiry (now_hour_utc >= T + d, i.e., delta >= d)
        - None if Cycle-Walking exceeded bound, bit 29 != 0, domain invalid, or AuthTag failed.
    Raises      : TypeError / ValueError on malformed inputs.
    """
    _require_bytes(k_pin, KEY_SIZE_32B, "k_pin")
    _require_u32(device_id, "device_id")
    _validate_ascii_digits(pin_code, PIN_DIGITS_LEN, "pin_code")
    _require_u32(candidate_start_hour_utc, "candidate_start_hour_utc")
    _require_u32(now_hour_utc, "now_hour_utc")

    c_val = int(pin_code, 10)
    if (c_val < 0) or (c_val >= PIN_DOMAIN_LIMIT):
        return None

    k_t = derive_pin_session_key(k_pin, device_id, candidate_start_hour_utc)

    # Inverse Cycle-Walking: repeat Feistel decryption until output falls back inside [0, 10^9 - 1]
    plain = c_val
    steps = 0
    found_in_domain = False
    for step_idx in range(1, max_steps + 1):
        plain = feistel_30bit_decrypt_block(k_t, plain)
        if plain < PIN_DOMAIN_LIMIT:
            steps = step_idx
            found_in_domain = True
            break

    if not found_in_domain:
        return None

    pad_bit29, duration_hours, pin_type, rx_tag = unpack_pin_plaintext(plain)
    if pad_bit29 != 0:
        return None

    # Condition 2: Domain validity check (rejects pin_type == 3 and out-of-range d)
    if pin_type == PIN_TYPE_DURATION:
        if (duration_hours < DURATION_MIN_HOURS) or (duration_hours > DURATION_MAX_HOURS):
            return None
    elif pin_type in (PIN_TYPE_ONETIME, PIN_TYPE_PERMANENT):
        if duration_hours != 0:
            return None
    else:
        return None

    # Condition 1: Constant-time AuthTag verification (17-bit)
    expected_tag = compute_pin_auth_tag(k_t, duration_hours, pin_type)
    if not hmac.compare_digest(
        struct.pack(">I", rx_tag),
        struct.pack(">I", expected_tag),
    ):
        return None

    # Condition 3: Real-time Duration validity (delta < d prevents late short-PIN activation)
    if pin_type == PIN_TYPE_DURATION:
        end_hour_utc = candidate_start_hour_utc + duration_hours
        if now_hour_utc >= end_hour_utc:
            return DecodedPinResult(
                status="PIN_EXPIRED",
                pin_type=pin_type,
                start_hour_utc=candidate_start_hour_utc,
                duration_hours=duration_hours,
                end_hour_utc=end_hour_utc,
                auth_tag=rx_tag,
                cycle_walk_steps=steps,
            )
    elif pin_type == PIN_TYPE_ONETIME:
        end_hour_utc = candidate_start_hour_utc + ACTIVATION_WINDOW_HOURS
    else:
        end_hour_utc = PERMANENT_END_HOUR_UTC

    return DecodedPinResult(
        status="OK",
        pin_type=pin_type,
        start_hour_utc=candidate_start_hour_utc,
        duration_hours=duration_hours,
        end_hour_utc=end_hour_utc,
        auth_tag=rx_tag,
        cycle_walk_steps=steps,
    )


def verify_offline_pin_phase2(
    k_pin: bytes,
    device_id: int,
    pin_code: str,
    now_utc_sec: int,
) -> tuple[str, DecodedPinResult | None]:
    """
    Purpose     : Execute Phase 2 24-hour backward trial decryption (delta = 0..23, plus -1 at
                  minute >= 58 to tolerate minor phone/DS3231 clock skew across hour boundary).
    Spec Ref    : Context Sec 3.5; Doc #4 Sec 2.3 Phase 2
    Parameters  :
        k_pin       [in] : bytes (32B), root Offline Time-PIN key.
        device_id   [in] : int (uint32), lock device ID.
        pin_code    [in] : str, 9 ASCII digit characters entered on keypad.
        now_utc_sec [in] : int (uint32), current DS3231 Unix UTC timestamp in seconds.
    Returns     : ("OK", DecodedPinResult) | ("PIN_EXPIRED", DecodedPinResult) | ("AUTH_FAIL", None).
    Raises      : TypeError / ValueError on invalid key, device_id, pin_code, or timestamp.
    """
    _require_u32(now_utc_sec, "now_utc_sec")
    now_hour_utc = now_utc_sec // 3600
    minute_in_hour = (now_utc_sec % 3600) // 60

    deltas: list[int] = list(range(ACTIVATION_WINDOW_HOURS))
    if minute_in_hour >= 58:
        # Check T = now_hour_utc + 1 when DS3231 is within 2 minutes of the next hour
        deltas.append(-1)

    expired_candidate: DecodedPinResult | None = None
    for delta in deltas:
        if now_hour_utc < delta:
            continue
        candidate_t = now_hour_utc - delta
        res = decrypt_and_verify_offline_pin_at_hour(
            k_pin=k_pin,
            device_id=device_id,
            pin_code=pin_code,
            candidate_start_hour_utc=candidate_t,
            now_hour_utc=now_hour_utc,
        )
        if res is not None:
            if res.status == "OK":
                return "OK", res
            if expired_candidate is None:
                expired_candidate = res

    if expired_candidate is not None:
        return "PIN_EXPIRED", expired_candidate
    return "AUTH_FAIL", None


# ==============================================================================
# SECTION 6: MASTER PIN (PBKDF2-HMAC-SHA256)
# ==============================================================================


def derive_master_pin_hash(
    pin_6digits: str,
    salt_16b: bytes,
    iterations: int = PBKDF2_ITERATIONS,
) -> bytes:
    """
    Purpose     : Hash the fixed 6-digit Master PIN using PBKDF2-HMAC-SHA256.
    Spec Ref    : Context Sec 3.6
    Parameters  :
        pin_6digits [in] : str, exactly 6 ASCII digits '0'..'9'.
        salt_16b    [in] : bytes (16B), per-PIN cryptographic random salt.
        iterations  [in] : int (>= 1, default 10000), PBKDF2 iteration count.
    Returns     : bytes (32B), derived key matching mbedtls_pkcs5_pbkdf2_hmac_ext().
    Raises      : TypeError / ValueError on invalid PIN digits, salt length, or iterations.
    """
    _validate_ascii_digits(pin_6digits, MASTER_PIN_LEN, "master_pin")
    _require_bytes(salt_16b, PBKDF2_SALT_SIZE, "salt_16b")
    if isinstance(iterations, bool) or (not isinstance(iterations, int)) or (iterations < 1):
        raise ValueError(f"iterations must be integer >= 1, got {iterations}")

    return hashlib.pbkdf2_hmac(
        "sha256",
        pin_6digits.encode("ascii"),
        salt_16b,
        iterations,
        dklen=PBKDF2_HASH_SIZE,
    )


# ==============================================================================
# SECTION 7: AUDIT LOG 20 BYTES HASH-CHAINED
# ==============================================================================


def build_audit_log_record(
    log_id: int,
    timestamp_utc: int,
    event_type: int,
    result_code: int,
    pin_short_id: bytes,
    prev_chain_hash: bytes = GENESIS_CHAIN_HASH,
) -> bytes:
    """
    Purpose     : Serialize a 20-byte hash-chained Audit Log record (Little-Endian body).
    Wire Layout : log_id(2B, u16_LE) || timestamp_utc(4B, u32_LE) || event_type(1B)
                  || result_code(1B) || pin_short_id(4B) || chain_hash(8B)
    Chain Rule  : chain_hash = SHA-256(prev_chain_hash[8B] || record_bytes[0..11])[:8]
    Spec Ref    : Context Sec 3.4; Doc #2 Sec 3.2
    Parameters  :
        log_id          [in] : int (uint16), monotonic sequence number of the log entry.
        timestamp_utc   [in] : int (uint32), DS3231 Unix UTC event timestamp in seconds.
        event_type      [in] : int (uint8), event identifier (0x01..0x09).
        result_code     [in] : int (uint8), 0x00=success or non-zero error/denial code.
        pin_short_id    [in] : bytes (4B), first 4 bytes of PinHash_8B or battery mV.
        prev_chain_hash [in] : bytes (8B, default 8x0x00), chain_hash of preceding record.
    Returns     : bytes (20B), serialized body (12B) + chain_hash (8B).
    Raises      : TypeError / ValueError on invalid field sizes or out-of-range integers.
    """
    _require_u16(log_id, "log_id")
    _require_u32(timestamp_utc, "timestamp_utc")
    _require_u8(event_type, "event_type")
    _require_u8(result_code, "result_code")
    _require_bytes(pin_short_id, 4, "pin_short_id")
    _require_bytes(prev_chain_hash, CHAIN_HASH_SIZE, "prev_chain_hash")

    body = struct.pack("<HIBB", log_id, timestamp_utc, event_type, result_code) + pin_short_id
    chain_hash = hashlib.sha256(prev_chain_hash + body).digest()[:CHAIN_HASH_SIZE]
    return body + chain_hash


def verify_audit_log_chain(
    records: list[bytes],
    anchor_chain_hash: bytes = GENESIS_CHAIN_HASH,
) -> tuple[bool, int | None]:
    """
    Purpose     : Verify the cryptographic hash-chain across an ordered sequence of 20B logs.
    Spec Ref    : Context Sec 3.4 (supports non-zero anchor_chain_hash after 200-log wrap-around)
    Parameters  :
        records           [in] : list[bytes], chronological list of 20-byte log records.
        anchor_chain_hash [in] : bytes (8B, default 8x0x00), preceding chain hash before record[0].
    Returns     : tuple[bool, int | None], `(True, None)` if intact; `(False, failing_idx)`
                  at the first corrupted or out-of-sequence record.
    Raises      : TypeError / ValueError if `anchor_chain_hash` != 8B or `records` not a list.
    Security    : Constant-time comparison per record via hmac.compare_digest().
    """
    _require_bytes(anchor_chain_hash, CHAIN_HASH_SIZE, "anchor_chain_hash")
    if not isinstance(records, list):
        raise TypeError("records must be a list of 20-byte records")

    prev_hash = anchor_chain_hash
    for idx, rec in enumerate(records):
        if (not isinstance(rec, bytes)) or (len(rec) != LOG_RECORD_SIZE):
            return False, idx
        body = rec[:LOG_RECORD_BODY_SIZE]
        rx_chain_hash = rec[LOG_RECORD_BODY_SIZE:]
        expected_hash = hashlib.sha256(prev_hash + body).digest()[:CHAIN_HASH_SIZE]
        if not hmac.compare_digest(rx_chain_hash, expected_hash):
            return False, idx
        prev_hash = rx_chain_hash

    return True, None
