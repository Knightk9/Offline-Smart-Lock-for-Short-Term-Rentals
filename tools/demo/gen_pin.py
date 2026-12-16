#!/usr/bin/env python3
"""
Demo Offline Time-PIN Generator for SmartLock ESP32 (`CONFIG_SL_DEMO_MODE`).

Reuses `tools/ref_crypto/smartlock_ref.py` (Single Source of Truth) to generate
9-digit Duration, One-Time, and Permanent PINs matching the DEMO firmware seed
and device_id (`0xA1B2C3D4`), and self-verifies each PIN with Phase 2 decode.
"""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

_REPO_ROOT = Path(__file__).resolve().parents[2]
_REF_DIR = _REPO_ROOT / "tools" / "ref_crypto"
if str(_REF_DIR) not in sys.path:
    sys.path.insert(0, str(_REF_DIR))

import smartlock_ref as ref  # noqa: E402

DEFAULT_DEMO_SEED_HEX = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
DEFAULT_DEMO_DEVICE_ID = 0xA1B2C3D4


def _parse_device_id(raw: str) -> int:
    val = int(raw, 0)
    if (val < 0) or (val > 0xFFFFFFFF):
        raise argparse.ArgumentTypeError("device_id must fit in uint32")
    return val


def _parse_seed(raw: str) -> bytes:
    cleaned = raw.strip().removeprefix("0x")
    data = bytes.fromhex(cleaned)
    if len(data) != 32:
        raise argparse.ArgumentTypeError("seed must be exactly 32 bytes (64 hex chars)")
    return data


def _generate_and_verify(
    k_pin: bytes,
    device_id: int,
    utc_sec: int,
    label: str,
    pin_type: int,
    duration_hours: int,
) -> ref.GeneratedPinResult:
    start_hour = utc_sec // 3600
    gen = ref.generate_offline_pin(
        k_pin=k_pin,
        device_id=device_id,
        start_hour_utc=start_hour,
        duration_hours=duration_hours,
        pin_type=pin_type,
    )
    status, decoded = ref.verify_offline_pin_phase2(
        k_pin=k_pin,
        device_id=device_id,
        pin_code=gen.pin_code,
        now_utc_sec=utc_sec,
    )
    if (status != "OK") or (decoded is None) or (decoded.pin_type != pin_type):
        raise RuntimeError(f"Self-verify failed for {label}: status={status}")
    return gen


def run_self_test() -> int:
    seed = bytes.fromhex(DEFAULT_DEMO_SEED_HEX)
    keys = ref.derive_keys(seed, DEFAULT_DEMO_DEVICE_ID)
    test_utc = 1797379200  # 2026-12-16 00:00:00 UTC

    for label, ptype, dur in (
        ("DURATION_24H", ref.PIN_TYPE_DURATION, 24),
        ("ONETIME", ref.PIN_TYPE_ONETIME, 0),
        ("PERMANENT", ref.PIN_TYPE_PERMANENT, 0),
    ):
        res = _generate_and_verify(keys.k_pin, DEFAULT_DEMO_DEVICE_ID, test_utc, label, ptype, dur)
        assert len(res.pin_code) == 9 and res.pin_code.isdigit()
        print(f"[PASS] {label}: {res.pin_code}# (start_hour={res.start_hour_utc}, "
              f"short_id={res.pin_hash_8b[:4].hex()})")

    # Verify late-hour forward skew boundary (minute >= 58)
    skew_utc = (test_utc // 3600) * 3600 + 58 * 60 + 10
    next_hour_pin = ref.generate_offline_pin(
        k_pin=keys.k_pin,
        device_id=DEFAULT_DEMO_DEVICE_ID,
        start_hour_utc=(skew_utc // 3600) + 1,
        duration_hours=12,
        pin_type=ref.PIN_TYPE_DURATION,
    )
    st_skew, dec_skew = ref.verify_offline_pin_phase2(
        k_pin=keys.k_pin,
        device_id=DEFAULT_DEMO_DEVICE_ID,
        pin_code=next_hour_pin.pin_code,
        now_utc_sec=skew_utc,
    )
    assert st_skew == "OK" and dec_skew is not None
    print(f"[PASS] CLOCK_SKEW_MIN58: {next_hour_pin.pin_code}# accepted at minute 58")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate demo 9-digit Offline Time-PINs.")
    parser.add_argument(
        "--type",
        choices=("all", "duration", "onetime", "permanent"),
        default="all",
        help="PIN type to generate (default: all)",
    )
    parser.add_argument(
        "--hours",
        type=int,
        default=24,
        help="Duration in hours for duration PIN (1..672, default: 24)",
    )
    parser.add_argument(
        "--utc",
        type=int,
        default=None,
        help="Target Unix UTC timestamp in seconds (default: current host UTC)",
    )
    parser.add_argument(
        "--device-id",
        type=_parse_device_id,
        default=DEFAULT_DEMO_DEVICE_ID,
        help="32-bit lock device_id (default: 0xA1B2C3D4)",
    )
    parser.add_argument(
        "--seed",
        type=_parse_seed,
        default=bytes.fromhex(DEFAULT_DEMO_SEED_HEX),
        help="32-byte Master_Seed in 64 hex chars (default: Vector-01 DEMO seed)",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run deterministic round-trip self-tests and exit",
    )

    args = parser.parse_args()
    if args.self_test:
        return run_self_test()

    if (args.hours < 1) or (args.hours > 672):
        parser.error("--hours must be between 1 and 672")

    utc_sec = int(time.time()) if args.utc is None else args.utc
    if utc_sec < 1767225600:
        parser.error("--utc must be >= 1767225600 (2026-01-01T00:00:00Z)")

    keys = ref.derive_keys(args.seed, args.device_id)
    start_hour = utc_sec // 3600

    print("=== SMARTLOCK DEMO PIN GENERATOR ===")
    print(f"Device ID      : 0x{args.device_id:08X} (SLOCK-{args.device_id & 0xFFFF:04X})")
    print(f"Target UTC     : {utc_sec} (start_hour_utc = {start_hour})")
    print("Master PIN     : 123456#")
    print("-" * 68)

    jobs: list[tuple[str, int, int]] = []
    if args.type in ("all", "duration"):
        jobs.append((f"Duration ({args.hours}h)", ref.PIN_TYPE_DURATION, args.hours))
    if args.type in ("all", "onetime"):
        jobs.append(("One-time", ref.PIN_TYPE_ONETIME, 0))
    if args.type in ("all", "permanent"):
        jobs.append(("Permanent", ref.PIN_TYPE_PERMANENT, 0))

    for label, ptype, dur in jobs:
        res = _generate_and_verify(keys.k_pin, args.device_id, utc_sec, label, ptype, dur)
        print(
            f"{label:<16}: {res.pin_code}#  | "
            f"PinHash_8B={res.pin_hash_8b.hex()} | short_id={res.pin_hash_8b[:4].hex()} | "
            f"CW_steps={res.cycle_walk_steps}"
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
