import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'primitives.dart';

/// Frame header `Flags` bits (SPEC §3.2).
abstract final class BleFrameFlag {
  static const encrypted = 0x01;
  static const isResponse = 0x02;
  static const hasMore = 0x04;
}

/// `K_ENC` / `K_MAC` derived from `Master_Seed` (SPEC §2.1). [toString]
/// never prints key bytes.
final class BleKeys {
  BleKeys._(this._enc, this._mac);

  factory BleKeys.derive(Uint8List masterSeed, int deviceId) {
    if (masterSeed.length != 32) {
      throw ArgumentError('masterSeed must be 32 bytes');
    }
    if (deviceId < 0 || deviceId > 0xFFFFFFFF) {
      throw ArgumentError('deviceId must fit in 32 bits');
    }
    final salt = Uint8List(4)
      ..buffer.asByteData().setUint32(0, deviceId, Endian.big);
    return BleKeys._(
      hkdfSha256(
        ikm: masterSeed,
        salt: salt,
        info: 'BLE_ENC_V1'.codeUnits,
        length: 16,
      ),
      hkdfSha256(
        ikm: masterSeed,
        salt: salt,
        info: 'BLE_MAC_V1'.codeUnits,
        length: 32,
      ),
    );
  }

  final Uint8List _enc;
  final Uint8List _mac;

  @override
  String toString() => 'BleKeys(<redacted>)';
}

/// Why a Mode B frame was rejected. Maps to `RESP_ERR` codes (SPEC §3.3).
enum BleFrameError {
  invalidFrame(0x01),
  hmacFailed(0x03),
  decryptFailed(0x04);

  const BleFrameError(this.code);
  final int code;
}

final class BleFrameException implements Exception {
  const BleFrameException(this.error);
  final BleFrameError error;

  @override
  String toString() => 'BleFrameException(${error.name})';
}

/// A verified, decrypted Mode B frame.
final class BleDecryptedFrame {
  const BleDecryptedFrame({
    required this.opcode,
    required this.flags,
    required this.plaintext,
  });

  final int opcode;
  final int flags;
  final Uint8List plaintext;
}

/// Mode B Encrypt-then-MAC (SPEC §3.2):
/// `Header[4] || IV[16] || AES-128-CBC(K_ENC, IV, PKCS#7(pt)) || Tag[16]`,
/// `Tag = HMAC-SHA256(K_MAC, Header || Nonce || IV || Ciphertext)[0..15]`.
final class BleFrameCodec {
  BleFrameCodec(this.keys, {Random? random})
    : _random = random ?? Random.secure();

  static const version = 0x01;
  static const headerSize = 4;
  static const ivSize = 16;
  static const tagSize = 16;
  static const nonceSize = 16;
  static const maxCiphertext = 128;

  final BleKeys keys;
  final Random _random;

  Uint8List encryptBleFrame({
    required int opcode,
    required int flags,
    required Uint8List nonce,
    required Uint8List plaintext,
    Uint8List? iv,
  }) {
    _checkNonce(nonce);
    final useIv =
        iv ??
        Uint8List.fromList(List.generate(ivSize, (_) => _random.nextInt(256)));
    if (useIv.length != ivSize) throw ArgumentError('iv must be 16 bytes');
    final padded = _pad(plaintext);
    if (padded.length > maxCiphertext) {
      throw ArgumentError('plaintext too long for one frame');
    }
    final ct = _cbc(true, useIv, padded);
    final header = Uint8List.fromList([
      version,
      opcode & 0xFF,
      (flags | BleFrameFlag.encrypted) & 0xFF,
      ct.length,
    ]);
    final tag = _tag(header, nonce, useIv, ct);
    return Uint8List.fromList([...header, ...useIv, ...ct, ...tag]);
  }

  /// Verifies the tag first (constant time), then decrypts. Throws
  /// [BleFrameException]; never returns unauthenticated bytes.
  BleDecryptedFrame decryptBleFrame({
    required Uint8List rawFrame,
    required Uint8List nonce,
  }) {
    _checkNonce(nonce);
    if (rawFrame.length < headerSize + ivSize + 16 + tagSize ||
        rawFrame[0] != version ||
        rawFrame[2] & BleFrameFlag.encrypted == 0) {
      throw const BleFrameException(BleFrameError.invalidFrame);
    }
    final ctLen = rawFrame[3];
    if (ctLen == 0 ||
        ctLen % 16 != 0 ||
        ctLen > maxCiphertext ||
        rawFrame.length != headerSize + ivSize + ctLen + tagSize) {
      throw const BleFrameException(BleFrameError.invalidFrame);
    }
    final header = Uint8List.sublistView(rawFrame, 0, headerSize);
    final iv = Uint8List.sublistView(rawFrame, headerSize, headerSize + ivSize);
    final ct = Uint8List.sublistView(
      rawFrame,
      headerSize + ivSize,
      headerSize + ivSize + ctLen,
    );
    final tag = Uint8List.sublistView(rawFrame, rawFrame.length - tagSize);
    final expected = _tag(header, nonce, iv, ct);
    var diff = 0;
    for (var i = 0; i < tagSize; i++) {
      diff |= expected[i] ^ tag[i];
    }
    if (diff != 0) throw const BleFrameException(BleFrameError.hmacFailed);
    final padded = _cbc(false, iv, ct);
    final pad = padded.last;
    if (pad < 1 || pad > 16) {
      throw const BleFrameException(BleFrameError.decryptFailed);
    }
    for (var i = padded.length - pad; i < padded.length; i++) {
      if (padded[i] != pad) {
        throw const BleFrameException(BleFrameError.decryptFailed);
      }
    }
    return BleDecryptedFrame(
      opcode: rawFrame[1],
      flags: rawFrame[2],
      plaintext: Uint8List.fromList(padded.sublist(0, padded.length - pad)),
    );
  }

  static void _checkNonce(Uint8List nonce) {
    if (nonce.length != nonceSize) {
      throw ArgumentError('nonce must be 16 bytes');
    }
  }

  static Uint8List _pad(Uint8List data) {
    final pad = 16 - data.length % 16;
    return Uint8List.fromList([...data, for (var i = 0; i < pad; i++) pad]);
  }

  Uint8List _cbc(bool encrypt, Uint8List iv, Uint8List data) {
    final cipher = CBCBlockCipher(AESEngine())
      ..init(encrypt, ParametersWithIV(KeyParameter(keys._enc), iv));
    final out = Uint8List(data.length);
    for (var off = 0; off < data.length; off += 16) {
      cipher.processBlock(data, off, out, off);
    }
    return out;
  }

  Uint8List _tag(
    Uint8List header,
    Uint8List nonce,
    Uint8List iv,
    Uint8List ct,
  ) => Uint8List.sublistView(
    HmacSha256(keys._mac).convert([...header, ...nonce, ...iv, ...ct]),
    0,
    tagSize,
  );
}

/// `RESP_ERR (0xFF)` exactly as the firmware sends it (`send_resp_err` in
/// `firmware/components/sl_sec/src/sl_ble_proto.c`): always Mode A, payload
/// `ref_opcode[1B] || err_code[1B]`, so the whole frame is
/// `01 FF 02 02 <ref_opcode> <err_code>`. SPEC §3.3 still lists a 1-byte
/// payload; the team follows the firmware.
final class BleRespErr {
  const BleRespErr({required this.refOpcode, required this.code});

  static const opcode = 0xFF;
  static const payloadSize = 2;
  static const frameSize = 4 + payloadSize;

  /// The command this error answers.
  final int refOpcode;

  /// `0x01`..`0x08` (SPEC §3.3).
  final int code;

  Uint8List toFrame() => Uint8List.fromList([
    BleFrameCodec.version,
    opcode,
    BleFrameFlag.isResponse,
    payloadSize,
    refOpcode,
    code,
  ]);

  /// True when [frame] claims to be a `RESP_ERR`, whatever its layout.
  static bool isRespErr(Uint8List frame) =>
      frame.length >= 2 && frame[1] == opcode;

  /// Parses the firmware layout; anything else (old 1-byte payload,
  /// encrypted, wrong length) is null.
  static BleRespErr? tryParse(Uint8List frame) {
    if (frame.length != frameSize ||
        frame[0] != BleFrameCodec.version ||
        frame[1] != opcode ||
        frame[2] & BleFrameFlag.encrypted != 0 ||
        frame[2] & BleFrameFlag.isResponse == 0 ||
        frame[3] != payloadSize) {
      return null;
    }
    return BleRespErr(refOpcode: frame[4], code: frame[5]);
  }
}
