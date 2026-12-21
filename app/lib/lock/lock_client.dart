import 'dart:math';
import 'dart:typed_data';

import '../crypto/ble_frame.dart';
import '../transport/lock_transport.dart';

/// The lock refused a command with `RESP_ERR (0xFF)`. [code] is null when
/// the error was for another command or not in the firmware layout.
final class LockCommandException implements Exception {
  const LockCommandException(this.opcode, this.code);

  final int opcode;
  final int? code;

  @override
  String toString() =>
      'LockCommandException(0x${opcode.toRadixString(16)}, code: $code)';
}

/// The reply could not be trusted: bad MAC, wrong opcode or bad payload.
final class LockReplyException implements Exception {
  const LockReplyException(this.message);
  final String message;

  @override
  String toString() => 'LockReplyException: $message';
}

/// `RESP_OK (0x80)` payload as the firmware sends it (`send_resp_ok`):
/// `ack_opcode | lock_state | batt_mv u16LE | unix_utc u32LE`.
final class LockStatus {
  const LockStatus({
    required this.ackOpcode,
    required this.lockState,
    required this.batteryMv,
    required this.unixUtc,
  });

  static const payloadSize = 8;

  factory LockStatus.parse(Uint8List plaintext) {
    if (plaintext.length != payloadSize) {
      throw const LockReplyException('RESP_OK must be 8 bytes');
    }
    final data = ByteData.sublistView(plaintext);
    return LockStatus(
      ackOpcode: plaintext[0],
      lockState: plaintext[1],
      batteryMv: data.getUint16(2, Endian.little),
      unixUtc: data.getUint32(4, Endian.little),
    );
  }

  /// Bolt state from the firmware (`sl_ble_proto.h`).
  static const locked = 0x00;
  static const unlocked = 0x01;

  final int ackOpcode;
  final int lockState;
  final int batteryMv;

  /// The lock's RTC, seconds since the Unix epoch (UTC).
  final int unixUtc;
}

/// One verified reply, with the `RESP_NONCE` that opened its session.
final class LockReply {
  const LockReply(this.hello, this.frame);
  final LockHello hello;
  final BleDecryptedFrame frame;
}

/// Sends owner commands the way the firmware expects them: every Mode B
/// command uses the nonce of a fresh `CMD_HELLO`, which the lock wipes
/// before decrypting (single use). Replies are verified under that nonce.
final class LockClient {
  LockClient(this.transport, BleKeys keys, {Random? random})
    : _codec = BleFrameCodec(keys, random: random);

  final LockTransport transport;
  final BleFrameCodec _codec;

  /// `CMD_HELLO`, then [opcode] with [plaintext] under that nonce.
  /// Throws [LockCommandException] on `RESP_ERR` and
  /// [LockReplyException] when the reply fails its MAC or is not a response.
  Future<LockReply> send(int opcode, List<int> plaintext) async {
    final hello = await transport.hello();
    final nonce = Uint8List.fromList(hello.nonce);
    final reply = await transport.command(
      _codec.encryptBleFrame(
        opcode: opcode,
        flags: 0,
        nonce: nonce,
        plaintext: Uint8List.fromList(plaintext),
      ),
    );
    if (BleRespErr.isRespErr(reply)) {
      final err = BleRespErr.tryParse(reply);
      throw LockCommandException(
        opcode,
        err != null && err.refOpcode == opcode ? err.code : null,
      );
    }
    final BleDecryptedFrame frame;
    try {
      frame = _codec.decryptBleFrame(rawFrame: reply, nonce: nonce);
    } on BleFrameException catch (e) {
      throw LockReplyException('Reply rejected: ${e.error.name}');
    }
    if (frame.flags & BleFrameFlag.isResponse == 0) {
      throw const LockReplyException('Reply is not marked as a response');
    }
    return LockReply(hello, frame);
  }

  /// `CMD_SYNC_TIME (0x21)` payload as the firmware and vector_03 use it:
  /// `unix_utc u32LE || tz_offset_min i16LE` (6 bytes). SPEC §3.3 still
  /// lists only `unix_utc`; the team follows the firmware. The firmware
  /// refuses times before 2026-01-01 and offsets outside -720..+840 min.
  static Uint8List syncTimePayload(int unixUtc, int tzOffsetMin) {
    if (unixUtc < minValidUtc || unixUtc > 0xFFFFFFFF) {
      throw RangeError.value(unixUtc, 'unixUtc');
    }
    RangeError.checkValueInInterval(tzOffsetMin, -720, 840, 'tzOffsetMin');
    return Uint8List(6)
      ..buffer.asByteData().setUint32(0, unixUtc, Endian.little)
      ..buffer.asByteData().setInt16(4, tzOffsetMin, Endian.little);
  }

  /// `SL_RTC_MIN_VALID_UTC`: 2026-01-01T00:00:00Z.
  static const minValidUtc = 1767225600;

  /// Sets the lock's clock to [now] (and its time zone offset); the lock
  /// trusts its RTC again and answers with its status.
  Future<LockStatus> syncTime(DateTime now) => sendForOk(
    BleOpcode.cmdSyncTime,
    syncTimePayload(
      now.millisecondsSinceEpoch ~/ 1000,
      now.timeZoneOffset.inMinutes,
    ),
  );

  /// `CMD_UNLOCK (0x20)` payload (vector_02, `sl_ble_proto.c`): 4 bytes,
  /// `0x01 00 00 00`; anything else is refused with `ERR_INVALID_FRAME`.
  static Uint8List unlockPayload() => Uint8List.fromList(const [1, 0, 0, 0]);

  /// Opens the bolt. The lock logs `0x01` and answers `RESP_OK` with
  /// `lock_state = 1`; a stuck motor is refused with `ERR_MOTOR_JAM`.
  Future<LockStatus> unlock() =>
      sendForOk(BleOpcode.cmdUnlock, unlockPayload());

  /// Length of the keypad master PIN (`SL_MASTER_PIN_LEN`).
  static const masterPinLength = 6;

  /// `CMD_CHANGE_MASTER_PIN (0x23)` payload (TV4 feedback §1.4, vector_04):
  /// `pin_len (0x06) || 6 ASCII digits` (7 bytes).
  static Uint8List changeMasterPinPayload(String pin) {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(pin)) {
      // The value is a PIN: never echo it.
      throw ArgumentError('Master PIN must be 6 digits');
    }
    return Uint8List.fromList([masterPinLength, ...pin.codeUnits]);
  }

  /// Sets the keypad master PIN. The lock stores it (PBKDF2) and answers
  /// `RESP_OK`; a failed save is refused with `ERR_STORAGE_FAIL`.
  Future<LockStatus> changeMasterPin(String pin) =>
      sendForOk(BleOpcode.cmdChangeMasterPin, changeMasterPinPayload(pin));

  /// `CMD_BLACKLIST_PIN (0x24)` payload (SPEC §3.3, vector_04):
  /// `pin_hash[8B] || expire_hour_utc u32LE` (12 bytes).
  static Uint8List blacklistPinPayload(List<int> pinHash8, int expireHourUtc) {
    if (pinHash8.length != 8) {
      throw ArgumentError.value(pinHash8.length, 'pinHash8', 'must be 8 bytes');
    }
    RangeError.checkValueInInterval(expireHourUtc, 0, 0xFFFFFFFF, 'expireHour');
    return Uint8List(12)
      ..setAll(0, pinHash8)
      ..buffer.asByteData().setUint32(8, expireHourUtc, Endian.little);
  }

  /// Revokes a guest PIN: the lock adds [pinHash8] to Blacklist B (at most
  /// 32 entries; a full list is refused with `ERR_STORAGE_FAIL`).
  Future<LockStatus> blacklistPin(List<int> pinHash8, int expireHourUtc) =>
      sendForOk(
        BleOpcode.cmdBlacklistPin,
        blacklistPinPayload(pinHash8, expireHourUtc),
      );

  /// [send] for commands answered by `RESP_OK` acknowledging [opcode].
  /// One command is a whole exchange, so the link is closed afterwards.
  Future<LockStatus> sendForOk(int opcode, List<int> plaintext) async {
    try {
      final reply = await send(opcode, plaintext);
      if (reply.frame.opcode != BleOpcode.respOk) {
        throw const LockReplyException('Expected RESP_OK');
      }
      final status = LockStatus.parse(reply.frame.plaintext);
      if (status.ackOpcode != opcode) {
        throw const LockReplyException('RESP_OK acknowledges another command');
      }
      return status;
    } finally {
      await endLockSession(transport);
    }
  }
}
