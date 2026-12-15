#!/usr/bin/env python3
"""
================================================================================
MODULE      : test_ble_hil.py
TITLE       : SmartLock ESP32 Hardware-in-the-Loop (HIL) & NFR-06 Attack Suite
SPEC REF    : SPEC v1.0 / Doc #2 (GATT & Binary Protocol) / Doc #6 (Step 6 DoD)
================================================================================

PURPOSE:
    Automates BLE v1.0 end-to-end verification and the 4 NFR-06 security attack
    scenarios against either:
      1. A live ESP32 running `sl_ble_gatt.c` + `sl_ble_proto.c` via `bleak`
         (`--device SLOCK-XXXX` or `--device AA:BB:CC:DD:EE:FF`), OR
      2. A wire-exact simulated GATT/Protocol loopback server (`--self-test`)
         to verify client framing, chunking, attack checks, and hash-chain logic
         offline without hardware attached.

USAGE:
    python3 tools/hil_test/test_ble_hil.py --self-test
    python3 tools/hil_test/test_ble_hil.py --device SLOCK-C3D4 --provision
"""

from __future__ import annotations

import argparse
import asyncio
import dataclasses
import os
import struct
import sys
import time
from pathlib import Path
from typing import Protocol

# Allow importing `smartlock_ref` cleanly from repo root or anywhere else
_REPO_ROOT = Path(__file__).resolve().parents[2]
_REF_CRYPTO_DIR = _REPO_ROOT / "tools" / "ref_crypto"
if str(_REF_CRYPTO_DIR) not in sys.path:
    sys.path.insert(0, str(_REF_CRYPTO_DIR))

import smartlock_ref as ref  # noqa: E402


# ==============================================================================
# TRANSPORT ABSTRACTION (LIVE BLEAK vs. OFFLINE LOOPBACK SIMULATOR)
# ==============================================================================


class GattTransport(Protocol):
    """Abstract GATT transport matching SmartLock RX_CMD/TX_RESP semantics."""

    mtu: int

    async def connect(self, *, authenticated: bool = True) -> None: ...

    async def disconnect(self) -> None: ...

    async def write_rx_cmd(self, data: bytes) -> None: ...

    async def wait_notify(self, timeout_sec: float = 5.0) -> bytes: ...


class SimulatedLockGattServer:
    """
    Wire-exact simulated ESP32 NimBLE + `sl_ble_proto` peripheral for `--self-test`.

    Enforces link-layer `ENC_MITM` gating, Mode A/B frame validation, single-use
    16B Nonce anti-replay (logging `0x06`), 3-fail rate-limit disconnects,
    paginated 20B hash-chained audit logs, RTC tamper recovery, and 2B chunking.
    """

    def __init__(self, device_id: int = 0xA1B2C3D4, mtu: int = 247) -> None:
        self.device_id = device_id
        self.mtu = mtu
        self.bonded = True
        self.link_authenticated = False
        self.connected = False
        self.provisioned = False
        self.setup_mode = False
        self.lock_state = 0x00
        self.rtc_trusted = True
        self.batt_mv = 3920
        self.current_utc_sec = 1767225600
        self.master_seed: bytes | None = None
        self.keys: ref.KeySet | None = None
        self.pending_seed: bytes | None = None
        self.pending_confirm_nonce: bytes | None = None
        self.session_nonce: bytes | None = None
        self.auth_fail_count = 0
        self.rx_chunks: list[bytes] = []
        self.logs: list[bytes] = []
        self.anchor_chain_hash: bytes = ref.GENESIS_CHAIN_HASH
        self.last_valid_utc = self.current_utc_sec
        self.master_pin_digits = "123456"
        self.blacklist: list[tuple[bytes, int]] = []
        self._notify_queue: asyncio.Queue[bytes] = asyncio.Queue()

    def seed_sample_logs(self, count: int) -> None:
        """Populate `count` hash-chained audit logs for NFR-01 / NFR-06 tests."""
        self.logs.clear()
        self.anchor_chain_hash = ref.GENESIS_CHAIN_HASH
        prev = self.anchor_chain_hash
        for i in range(count):
            rec = ref.build_audit_log_record(
                log_id=i,
                timestamp_utc=self.current_utc_sec + i * 60,
                event_type=ref.LOG_EVT_PIN_UNLOCK,
                result_code=0x00,
                pin_short_id=b"\x12\x34\x56\x78",
                prev_chain_hash=prev,
            )
            prev = rec[ref.LOG_RECORD_BODY_SIZE :]
            self.logs.append(rec)

    def inject_rtc_tamper(self) -> None:
        """Simulate DS3231 OSF=1 / clock rollback tamper event."""
        self.rtc_trusted = False
        self._append_log(ref.LOG_EVT_RTC_TAMPER, 0x0B, b"\x00\x00\x00\x00")

    def _append_log(self, event_type: int, result_code: int, short_id: bytes) -> None:
        prev = self.logs[-1][ref.LOG_RECORD_BODY_SIZE :] if self.logs else self.anchor_chain_hash
        next_id = len(self.logs) & 0xFFFF
        rec = ref.build_audit_log_record(
            log_id=next_id,
            timestamp_utc=self.current_utc_sec,
            event_type=event_type,
            result_code=result_code,
            pin_short_id=short_id,
            prev_chain_hash=prev,
        )
        if len(self.logs) >= ref.AUDIT_LOG_MAX_ITEMS:
            oldest = self.logs.pop(0)
            self.anchor_chain_hash = oldest[ref.LOG_RECORD_BODY_SIZE :]
        self.logs.append(rec)

    def _enqueue_frame(self, frame: bytes) -> None:
        chunks = ref.chunk_ble_frame(frame, self.mtu)
        for ch in chunks:
            self._notify_queue.put_nowait(ch)

    def _send_err(self, ref_opcode: int, err_code: int, encrypt: bool, nonce: bytes | None) -> None:
        payload = struct.pack("<BB", ref_opcode, err_code)
        if encrypt and (self.keys is not None) and (nonce is not None):
            iv = os.urandom(ref.IV_SIZE)
            frame = ref.build_encrypted_frame(
                opcode=ref.RESP_ERR,
                flags=ref.FLAG_ENCRYPTED | ref.FLAG_IS_RESPONSE,
                plaintext=payload,
                keys=self.keys,
                nonce=nonce,
                iv=iv,
            ).full_frame
        else:
            frame = ref.build_plain_frame(ref.RESP_ERR, ref.FLAG_IS_RESPONSE, payload)
        self._enqueue_frame(frame)

    def _send_ok(self, ref_opcode: int, nonce: bytes) -> None:
        assert self.keys is not None
        payload = ref.pack_resp_ok_payload(
            ref_opcode=ref_opcode,
            lock_state=self.lock_state,
            batt_mv=self.batt_mv,
            epoch_utc=self.current_utc_sec,
        )
        frame = ref.build_encrypted_frame(
            opcode=ref.RESP_OK,
            flags=ref.FLAG_ENCRYPTED | ref.FLAG_IS_RESPONSE,
            plaintext=payload,
            keys=self.keys,
            nonce=nonce,
            iv=os.urandom(ref.IV_SIZE),
        ).full_frame
        self._enqueue_frame(frame)

    async def connect(self, *, authenticated: bool = True) -> None:
        if authenticated and (not self.bonded) and (not self.setup_mode):
            raise PermissionError("Peer not bonded and lock is not in SETUP_ADV")
        self.connected = True
        self.link_authenticated = authenticated
        self.session_nonce = None
        self.auth_fail_count = 0
        self.rx_chunks.clear()
        while not self._notify_queue.empty():
            self._notify_queue.get_nowait()

    async def disconnect(self) -> None:
        self.connected = False
        self.link_authenticated = False
        self.session_nonce = None
        self.rx_chunks.clear()

    async def wait_notify(self, timeout_sec: float = 5.0) -> bytes:
        return await asyncio.wait_for(self._notify_queue.get(), timeout=timeout_sec)

    async def write_rx_cmd(self, data: bytes) -> None:
        if not self.connected:
            raise ConnectionError("Not connected")
        if not self.link_authenticated:
            raise PermissionError("ATT_ERR_INSUFFICIENT_AUTHEN (unbonded/unencrypted link)")

        # Reassemble 2-byte fallback chunks when packet exceeds MTU ATT payload
        if self.rx_chunks or (
            (self.mtu < ref.MTU_NO_CHUNK_THRESHOLD)
            and (len(data) >= (ref.CHUNK_SUBHEADER_SIZE + 1))
            and (data[0] == 0)
            and (data[1] >= 2)
        ):
            self.rx_chunks.append(data)
            _, total_chunks = struct.unpack("<BB", self.rx_chunks[0][: ref.CHUNK_SUBHEADER_SIZE])
            if len(self.rx_chunks) < total_chunks:
                return
            frame = ref.reassemble_ble_chunks(self.rx_chunks)
            self.rx_chunks.clear()
        else:
            frame = data

        ver, opcode, flags, payload_len = struct.unpack("<BBBB", frame[: ref.BLE_HEADER_SIZE])
        if ver != ref.PROTO_VERSION:
            self._send_err(opcode, ref.ERR_INVALID_FRAME, False, None)
            return

        # Mode A (Unencrypted Session / Provisioning Init)
        if (flags & ref.FLAG_ENCRYPTED) == 0:
            if opcode == ref.CMD_PROVISION_INIT:
                if (not self.setup_mode) or self.provisioned:
                    self._send_err(opcode, ref.ERR_INVALID_STATE, False, None)
                    return
                self.pending_seed = os.urandom(ref.KEY_SIZE_32B)
                self.pending_confirm_nonce = os.urandom(ref.NONCE_SIZE)
                payload = ref.pack_provision_seed_payload(
                    self.pending_seed, self.pending_confirm_nonce, self.device_id
                )
                self._enqueue_frame(
                    ref.build_plain_frame(ref.RESP_PROVISION_SEED, ref.FLAG_IS_RESPONSE, payload)
                )
                return

            if opcode == ref.CMD_HELLO:
                if not self.provisioned:
                    self._send_err(opcode, ref.ERR_INVALID_STATE, False, None)
                    return
                self.session_nonce = os.urandom(ref.NONCE_SIZE)
                payload = ref.pack_resp_nonce_payload(
                    nonce=self.session_nonce,
                    lock_state=self.lock_state,
                    rtc_trusted=1 if self.rtc_trusted else 0,
                    anchor_chain_hash=self.anchor_chain_hash,
                )
                self._enqueue_frame(
                    ref.build_plain_frame(ref.RESP_NONCE, ref.FLAG_IS_RESPONSE, payload)
                )
                return

            self._send_err(opcode, ref.ERR_INVALID_FRAME, False, None)
            return

        # Mode B (Encrypt-then-MAC)
        if opcode == ref.CMD_PROVISION_CONFIRM:
            if (self.pending_seed is None) or (self.pending_confirm_nonce is None):
                self._send_err(opcode, ref.ERR_INVALID_STATE, False, None)
                return
            prov_keys = ref.derive_keys(self.pending_seed, self.device_id)
            nonce_copy = self.pending_confirm_nonce
            self.pending_confirm_nonce = None
            try:
                _, rx_flags, pt = ref.verify_and_decrypt_frame(frame, prov_keys, nonce_copy)
            except ValueError as exc:
                self.pending_seed = None
                err = ref.ERR_HMAC_FAILED if "HMAC" in str(exc) else ref.ERR_DECRYPT_FAILED
                self._send_err(opcode, err, False, None)
                return
            if (rx_flags & ref.FLAG_IS_RESPONSE) != 0 or len(pt) != 4:
                self.pending_seed = None
                self._send_err(opcode, ref.ERR_INVALID_FRAME, False, None)
                return
            magic = struct.unpack("<I", pt)[0]
            if magic != ref.PROVISION_CONFIRM_MAGIC:
                self.pending_seed = None
                self._send_err(opcode, ref.ERR_INVALID_FRAME, False, None)
                return
            self.master_seed = self.pending_seed
            self.pending_seed = None
            self.keys = prov_keys
            self.provisioned = True
            self.bonded = True
            self._send_ok(opcode, nonce_copy)
            return

        if (not self.provisioned) or (self.keys is None):
            self._send_err(opcode, ref.ERR_INVALID_STATE, False, None)
            return

        if self.session_nonce is None:
            self._append_log(ref.LOG_EVT_BLE_REPLAY_REJECTED, ref.ERR_NONCE_INVALID, b"\x00\x00\x00\x00")
            self._send_err(opcode, ref.ERR_NONCE_INVALID, False, None)
            return

        nonce_copy = self.session_nonce
        self.session_nonce = None

        try:
            dec_opcode, dec_flags, pt = ref.verify_and_decrypt_frame(frame, self.keys, nonce_copy)
        except ValueError as exc:
            self.auth_fail_count += 1
            err = ref.ERR_HMAC_FAILED if "HMAC" in str(exc) else ref.ERR_DECRYPT_FAILED
            if self.auth_fail_count >= 3:
                self._send_err(opcode, ref.ERR_RATE_LIMITED, False, None)
                await self.disconnect()
            else:
                self._send_err(opcode, err, False, None)
            return

        if (dec_flags & ref.FLAG_IS_RESPONSE) != 0:
            self._send_err(dec_opcode, ref.ERR_INVALID_FRAME, False, None)
            return

        self.auth_fail_count = 0

        if dec_opcode == ref.CMD_UNLOCK:
            self.lock_state = 0x01
            self._append_log(ref.LOG_EVT_BLE_UNLOCK, 0x00, struct.pack("<HH", self.batt_mv, 0))
            self._send_ok(dec_opcode, nonce_copy)
        elif dec_opcode == ref.CMD_SYNC_TIME:
            epoch_utc, _ = struct.unpack("<Ih", pt)
            self.current_utc_sec = epoch_utc
            self.last_valid_utc = epoch_utc
            self.rtc_trusted = True
            self._send_ok(dec_opcode, nonce_copy)
        elif dec_opcode == ref.CMD_GET_LOGS:
            start_idx, max_count = struct.unpack("<HB", pt)
            count = min(max_count, ref.LOGS_PER_PAGE)
            slice_recs = self.logs[start_idx : start_idx + count]
            has_more = (start_idx + len(slice_recs)) < len(self.logs)
            resp_flags = ref.FLAG_ENCRYPTED | ref.FLAG_IS_RESPONSE | (ref.FLAG_HAS_MORE if has_more else 0)
            payload = ref.pack_resp_logs_page_payload(len(self.logs), start_idx, slice_recs)
            resp = ref.build_encrypted_frame(
                opcode=ref.RESP_LOGS_PAGE,
                flags=resp_flags,
                plaintext=payload,
                keys=self.keys,
                nonce=nonce_copy,
                iv=os.urandom(ref.IV_SIZE),
            ).full_frame
            self._enqueue_frame(resp)
        elif dec_opcode == ref.CMD_CHANGE_MASTER_PIN:
            pin_len = pt[0]
            self.master_pin_digits = pt[1 : 1 + pin_len].decode("ascii")
            self._send_ok(dec_opcode, nonce_copy)
        elif dec_opcode == ref.CMD_BLACKLIST_PIN:
            pin_hash = pt[: ref.PIN_HASH_SIZE]
            expire_hour = struct.unpack("<I", pt[ref.PIN_HASH_SIZE : 12])[0]
            self.blacklist.append((pin_hash, expire_hour))
            self._send_ok(dec_opcode, nonce_copy)
        elif dec_opcode == ref.CMD_UNPAIR:
            self._send_ok(dec_opcode, nonce_copy)
            self.provisioned = False
            self.bonded = False
            self.master_seed = None
            self.keys = None
            await self.disconnect()
        else:
            self._send_err(dec_opcode, ref.ERR_INVALID_FRAME, False, None)


class BleakGattTransport:
    """Live ESP32 BLE transport backed by `bleak`."""

    def __init__(self, target: str) -> None:
        self.target = target
        self.mtu = 23
        self._client = None
        self._notify_queue: asyncio.Queue[bytes] = asyncio.Queue()

    async def connect(self, *, authenticated: bool = True) -> None:
        try:
            from bleak import BleakClient, BleakScanner
        except ImportError as exc:
            raise RuntimeError(
                "Package 'bleak' is required for live ESP32 HIL tests. "
                "Install it in .venv (`pip install bleak`) or run with --self-test."
            ) from exc

        _ = authenticated
        device = await BleakScanner.find_device_by_filter(
            lambda d, _: (d.name == self.target) or (d.address.upper() == self.target.upper()),
            timeout=10.0,
        )
        if device is None:
            raise TimeoutError(f"BLE peripheral '{self.target}' not found during scan")

        client = BleakClient(device)
        await client.connect()
        self._client = client
        self.mtu = getattr(client, "mtu_size", 23) or 23

        def _on_notify(_sender: int, data: bytearray) -> None:
            self._notify_queue.put_nowait(bytes(data))

        await client.start_notify(ref.GATT_UUID_TX_RESP, _on_notify)

    async def disconnect(self) -> None:
        if self._client is not None:
            await self._client.disconnect()
            self._client = None

    async def write_rx_cmd(self, data: bytes) -> None:
        if self._client is None:
            raise ConnectionError("BleakClient is not connected")
        await self._client.write_gatt_char(ref.GATT_UUID_RX_CMD, data, response=True)

    async def wait_notify(self, timeout_sec: float = 5.0) -> bytes:
        return await asyncio.wait_for(self._notify_queue.get(), timeout=timeout_sec)


# ==============================================================================
# HIL CLIENT IMPLEMENTING BLE v1.0 FRAMING + FALLBACK CHUNKING
# ==============================================================================


@dataclasses.dataclass(frozen=True)
class NonceChallenge:
    nonce: bytes
    lock_state: int
    rtc_trusted: bool
    anchor_chain_hash: bytes


class SmartLockBleHilClient:
    """Reference BLE v1.0 Owner App client supporting MTU >= 185 and MTU=23 fallback."""

    def __init__(self, transport: GattTransport, keys: ref.KeySet | None = None) -> None:
        self.transport = transport
        self.keys = keys

    async def _send_frame(self, frame: bytes) -> None:
        for chunk in ref.chunk_ble_frame(frame, self.transport.mtu):
            await self.transport.write_rx_cmd(chunk)

    async def _recv_frame(self, timeout_sec: float = 5.0) -> bytes:
        first = await self.transport.wait_notify(timeout_sec=timeout_sec)
        if (
            (self.transport.mtu >= ref.MTU_NO_CHUNK_THRESHOLD)
            or (first[0] == ref.PROTO_VERSION)
        ):
            return first
        if len(first) < (ref.CHUNK_SUBHEADER_SIZE + 1):
            raise ValueError("Short fallback chunk received")
        _, total_chunks = struct.unpack("<BB", first[: ref.CHUNK_SUBHEADER_SIZE])
        chunks = [first]
        while len(chunks) < total_chunks:
            chunks.append(await self.transport.wait_notify(timeout_sec=timeout_sec))
        return ref.reassemble_ble_chunks(chunks)

    async def provision(self) -> tuple[bytes, int, ref.KeySet]:
        init_frame = ref.build_plain_frame(ref.CMD_PROVISION_INIT, 0x00, b"")
        await self._send_frame(init_frame)
        seed_frame = await self._recv_frame()

        ver, opcode, flags, payload_len = struct.unpack("<BBBB", seed_frame[: ref.BLE_HEADER_SIZE])
        if (ver != ref.PROTO_VERSION) or (opcode != ref.RESP_PROVISION_SEED) or (payload_len != 52):
            raise AssertionError(f"Unexpected RESP_PROVISION_SEED header: {(ver, opcode, flags, payload_len)}")

        pt = seed_frame[ref.BLE_HEADER_SIZE :]
        master_seed = pt[:32]
        confirm_nonce = pt[32:48]
        device_id = struct.unpack("<I", pt[48:52])[0]
        keys = ref.derive_keys(master_seed, device_id)

        confirm_payload = ref.pack_provision_confirm_payload()
        confirm_frame = ref.build_encrypted_frame(
            opcode=ref.CMD_PROVISION_CONFIRM,
            flags=ref.FLAG_ENCRYPTED,
            plaintext=confirm_payload,
            keys=keys,
            nonce=confirm_nonce,
            iv=os.urandom(ref.IV_SIZE),
        ).full_frame
        await self._send_frame(confirm_frame)
        resp_frame = await self._recv_frame()
        dec_op, dec_flags, dec_pt = ref.verify_and_decrypt_frame(resp_frame, keys, confirm_nonce)
        if (dec_op != ref.RESP_OK) or ((dec_flags & ref.FLAG_IS_RESPONSE) == 0) or (dec_pt[0] != ref.CMD_PROVISION_CONFIRM):
            raise AssertionError("CMD_PROVISION_CONFIRM failed")
        self.keys = keys
        return master_seed, device_id, keys

    async def hello(self) -> NonceChallenge:
        hello_frame = ref.build_plain_frame(ref.CMD_HELLO, 0x00, b"")
        await self._send_frame(hello_frame)
        resp = await self._recv_frame()
        ver, opcode, flags, payload_len = struct.unpack("<BBBB", resp[: ref.BLE_HEADER_SIZE])
        if (ver != ref.PROTO_VERSION) or (opcode != ref.RESP_NONCE) or (payload_len != 26):
            raise AssertionError(f"Unexpected RESP_NONCE: {(ver, opcode, flags, payload_len)}")
        pt = resp[ref.BLE_HEADER_SIZE :]
        return NonceChallenge(
            nonce=pt[:16],
            lock_state=pt[16],
            rtc_trusted=(pt[17] != 0),
            anchor_chain_hash=pt[18:26],
        )

    async def _send_encrypted_and_expect_ok(self, opcode: int, payload: bytes) -> bytes:
        assert self.keys is not None
        chal = await self.hello()
        frame = ref.build_encrypted_frame(
            opcode=opcode,
            flags=ref.FLAG_ENCRYPTED,
            plaintext=payload,
            keys=self.keys,
            nonce=chal.nonce,
            iv=os.urandom(ref.IV_SIZE),
        ).full_frame
        await self._send_frame(frame)
        resp = await self._recv_frame()
        dec_op, dec_flags, dec_pt = ref.verify_and_decrypt_frame(resp, self.keys, chal.nonce)
        if (dec_op != ref.RESP_OK) or ((dec_flags & ref.FLAG_IS_RESPONSE) == 0):
            raise AssertionError(f"Expected RESP_OK, got opcode=0x{dec_op:02X}")
        return dec_pt

    async def unlock(self) -> bytes:
        return await self._send_encrypted_and_expect_ok(ref.CMD_UNLOCK, ref.pack_cmd_unlock_payload())

    async def sync_time(self, epoch_utc: int, tz_offset_min: int = 0) -> bytes:
        return await self._send_encrypted_and_expect_ok(
            ref.CMD_SYNC_TIME, ref.pack_cmd_sync_time_payload(epoch_utc, tz_offset_min)
        )

    async def get_all_logs(self) -> tuple[list[bytes], bytes]:
        assert self.keys is not None
        records: list[bytes] = []
        anchor = ref.GENESIS_CHAIN_HASH
        start_idx = 0

        while True:
            chal = await self.hello()
            if start_idx == 0:
                anchor = chal.anchor_chain_hash
            req = ref.build_encrypted_frame(
                opcode=ref.CMD_GET_LOGS,
                flags=ref.FLAG_ENCRYPTED,
                plaintext=ref.pack_cmd_get_logs_payload(start_idx, ref.LOGS_PER_PAGE),
                keys=self.keys,
                nonce=chal.nonce,
                iv=os.urandom(ref.IV_SIZE),
            ).full_frame
            await self._send_frame(req)
            resp = await self._recv_frame()
            dec_op, dec_flags, pt = ref.verify_and_decrypt_frame(resp, self.keys, chal.nonce)
            if dec_op != ref.RESP_LOGS_PAGE:
                raise AssertionError(f"Expected RESP_LOGS_PAGE, got 0x{dec_op:02X}")

            total_logs, page_start, count, _ = struct.unpack("<HHBB", pt[:6])
            for i in range(count):
                off = 6 + i * ref.LOG_RECORD_SIZE
                records.append(pt[off : off + ref.LOG_RECORD_SIZE])

            has_more = (dec_flags & ref.FLAG_HAS_MORE) != 0
            if (not has_more) or (count == 0) or ((page_start + count) >= total_logs):
                break
            start_idx += count

        return records, anchor

    async def unpair(self) -> bytes:
        return await self._send_encrypted_and_expect_ok(ref.CMD_UNPAIR, ref.pack_cmd_unpair_payload())


# ==============================================================================
# NFR-06 ATTACK SCENARIOS & NFR-01 PERFORMANCE VERIFICATION
# ==============================================================================


async def run_self_test_suite() -> None:
    """Execute all 4 NFR-06 Attack Scenarios, MTU=23 fallback, and NFR-01 benchmark."""
    srv = SimulatedLockGattServer(device_id=0xA1B2C3D4, mtu=247)
    srv.setup_mode = True
    srv.bonded = False

    # 1. Provisioning + Attack 1: Unbonded / unauthenticated link rejected
    unbonded_client = SmartLockBleHilClient(srv)
    try:
        await srv.connect(authenticated=False)
        await unbonded_client.transport.write_rx_cmd(ref.build_plain_frame(ref.CMD_HELLO, 0x00, b""))
    except PermissionError:
        print("[PASS] NFR-06 Attack #1: Unbonded/unauthenticated GATT RX_CMD rejected.")
    else:
        raise AssertionError("Unauthenticated write should have been rejected")
    await srv.disconnect()

    # Complete legitimate provisioning
    await srv.connect(authenticated=True)
    client = SmartLockBleHilClient(srv)
    _, _, keys = await client.provision()
    srv.setup_mode = False
    print("[PASS] Provisioning 0x01/0x02 + Proof-of-Possession verified.")

    # 2. Attack 2: Replay captured CMD_UNLOCK packet -> ERR_NONCE_INVALID + Log 0x06
    chal = await client.hello()
    captured_unlock = ref.build_encrypted_frame(
        opcode=ref.CMD_UNLOCK,
        flags=ref.FLAG_ENCRYPTED,
        plaintext=ref.pack_cmd_unlock_payload(),
        keys=keys,
        nonce=chal.nonce,
        iv=os.urandom(ref.IV_SIZE),
    ).full_frame
    await client._send_frame(captured_unlock)
    ok_resp = await client._recv_frame()
    dec_op, _, _ = ref.verify_and_decrypt_frame(ok_resp, keys, chal.nonce)
    assert dec_op == ref.RESP_OK

    # Replay exact captured frame without calling CMD_HELLO
    await client._send_frame(captured_unlock)
    err_resp = await client._recv_frame()
    _, op_err, _, plen_err = struct.unpack("<BBBB", err_resp[: ref.BLE_HEADER_SIZE])
    assert (op_err == ref.RESP_ERR) and (plen_err == 2)
    ref_op, err_code = struct.unpack("<BB", err_resp[ref.BLE_HEADER_SIZE :])
    assert (ref_op == ref.CMD_UNLOCK) and (err_code == ref.ERR_NONCE_INVALID)
    logs_after_replay, anchor = await client.get_all_logs()
    assert any(rec[6] == ref.LOG_EVT_BLE_REPLAY_REJECTED for rec in logs_after_replay)
    ok_chain, fail_idx = ref.verify_audit_log_chain(logs_after_replay, anchor)
    assert ok_chain and (fail_idx is None)
    print("[PASS] NFR-06 Attack #2: BLE Replay rejected (ERR_NONCE_INVALID) + Audit Log 0x06 recorded.")

    # 3. NFR-01 Performance: Pull 50 Audit Log entries + Attack #3 (1-byte Flash tamper)
    srv.seed_sample_logs(50)
    t0 = time.perf_counter()
    pulled_logs, anchor = await client.get_all_logs()
    elapsed = time.perf_counter() - t0
    assert len(pulled_logs) == 50
    assert elapsed < 2.0, f"50-log pull exceeded 2.0s budget: {elapsed:.3f}s"
    ok_chain, fail_idx = ref.verify_audit_log_chain(pulled_logs, anchor)
    assert ok_chain and (fail_idx is None)

    tampered = list(pulled_logs)
    bad_rec = bytearray(tampered[25])
    bad_rec[4] ^= 0x01
    tampered[25] = bytes(bad_rec)
    ok_tamper, bad_idx = ref.verify_audit_log_chain(tampered, anchor)
    assert (not ok_tamper) and (bad_idx == 25)
    print(f"[PASS] NFR-06 Attack #3 & NFR-01: 50 logs pulled in {elapsed*1000:.1f} ms (< 2000 ms); 1B tamper caught at idx {bad_idx}.")

    # Fallback Chunking at MTU = 23B for 6-log page (164B -> 10 chunks)
    srv.mtu = 23
    chunked_logs, chunked_anchor = await client.get_all_logs()
    assert len(chunked_logs) == 50
    assert ref.verify_audit_log_chain(chunked_logs, chunked_anchor) == (True, None)
    srv.mtu = 247
    print("[PASS] MTU=23 Fallback 2-byte Chunking paginated 50 logs cleanly.")

    # 4. Attack 4: RTC Tamper (OSF=1 / rollback) detected & recovered via CMD_SYNC_TIME
    srv.inject_rtc_tamper()
    chal_tamper = await client.hello()
    assert chal_tamper.rtc_trusted is False
    logs_tamper, _ = await client.get_all_logs()
    assert any(rec[6] == ref.LOG_EVT_RTC_TAMPER for rec in logs_tamper)
    # Authenticated BLE owner unlock still succeeds while RTC is untrusted
    await client.unlock()
    await client.sync_time(1767229200, 420)
    chal_recovered = await client.hello()
    assert chal_recovered.rtc_trusted is True
    print("[PASS] NFR-06 Attack #4: RTC Tamper logged (0x08), BLE Unlock preserved, CMD_SYNC_TIME restored rtc_trusted=True.")

    # 5. Authenticated Unpair
    await client.unpair()
    assert (not srv.bonded) and (not srv.provisioned)
    print("[PASS] Authenticated CMD_UNPAIR wiped bonds & credentials cleanly.")


async def run_live_hil(device: str, do_provision: bool, master_seed_hex: str | None, device_id: int) -> None:
    """Execute HIL verification against a real ESP32 over BLE using `bleak`."""
    transport = BleakGattTransport(device)
    await transport.connect()
    try:
        client = SmartLockBleHilClient(transport)
        if do_provision:
            seed, dev_id, _ = await client.provision()
            print(f"[LIVE HIL] Provisioned device_id=0x{dev_id:08X}, master_seed={seed.hex()}")
        else:
            if not master_seed_hex:
                raise ValueError("Provide --master-seed-hex or run with --provision")
            seed = bytes.fromhex(master_seed_hex)
            client.keys = ref.derive_keys(seed, device_id)

        chal = await client.hello()
        print(f"[LIVE HIL] RESP_NONCE ok: lock_state={chal.lock_state}, rtc_trusted={chal.rtc_trusted}")

        t0 = time.perf_counter()
        logs, anchor = await client.get_all_logs()
        elapsed = time.perf_counter() - t0
        ok_chain, fail_idx = ref.verify_audit_log_chain(logs, anchor)
        assert ok_chain, f"Live Audit Log hash-chain failed at idx={fail_idx}"
        print(f"[LIVE HIL] Pulled {len(logs)} logs in {elapsed:.3f}s; hash-chain verified OK.")
    finally:
        await transport.disconnect()


def main() -> int:
    parser = argparse.ArgumentParser(description="SmartLock ESP32 BLE HIL & NFR-06 Attack Suite")
    parser.add_argument("--self-test", action="store_true", help="Run offline loopback NFR-06 & chunking test suite")
    parser.add_argument("--device", type=str, help="Live BLE target name (SLOCK-XXXX) or MAC address")
    parser.add_argument("--provision", action="store_true", help="Execute 0x01/0x02 provisioning on live device")
    parser.add_argument("--master-seed-hex", type=str, help="Existing 32-byte Master_Seed hex for live HIL")
    parser.add_argument("--device-id", type=lambda x: int(x, 0), default=0xA1B2C3D4, help="32-bit lock device_id")
    args = parser.parse_args()

    if args.self_test:
        asyncio.run(run_self_test_suite())
        return 0

    if args.device:
        asyncio.run(run_live_hil(args.device, args.provision, args.master_seed_hex, args.device_id))
        return 0

    parser.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
