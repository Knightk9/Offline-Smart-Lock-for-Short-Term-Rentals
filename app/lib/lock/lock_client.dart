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

  /// [send] for commands answered by `RESP_OK` acknowledging [opcode].
  Future<LockStatus> sendForOk(int opcode, List<int> plaintext) async {
    final reply = await send(opcode, plaintext);
    if (reply.frame.opcode != BleOpcode.respOk) {
      throw const LockReplyException('Expected RESP_OK');
    }
    final status = LockStatus.parse(reply.frame.plaintext);
    if (status.ackOpcode != opcode) {
      throw const LockReplyException('RESP_OK acknowledges another command');
    }
    return status;
  }
}
