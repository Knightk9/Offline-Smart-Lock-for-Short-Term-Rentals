import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// SPEC §2.2 `type` field (2 bits). `0b11` is reserved.
enum PinType {
  duration(0),
  oneTime(1),
  permanent(2);

  const PinType(this.code);
  final int code;
}

/// A decoded, authenticated Time-PIN (SPEC §2.2 decryption).
typedef OfflinePinInfo = ({PinType type, int durationHours});

/// HKDF-SHA256 (RFC 5869).
Uint8List hkdfSha256({
  required List<int> ikm,
  required List<int> salt,
  required List<int> info,
  required int length,
}) {
  RangeError.checkValueInInterval(length, 1, 255 * 32, 'length');
  final prk = Hmac(sha256, salt).convert(ikm).bytes;
  final out = BytesBuilder(copy: false);
  var block = <int>[];
  for (var i = 1; out.length < length; i++) {
    block = Hmac(sha256, prk).convert([...block, ...info, i]).bytes;
    out.add(block);
  }
  return Uint8List.sublistView(out.takeBytes(), 0, length);
}

/// `K_PIN = HKDF-SHA256(Master_Seed, uint32_BE(device_id), "PIN_FEISTEL_V1")`
/// (SPEC §2.1).
Uint8List deriveKPin(Uint8List masterSeed, int deviceId) {
  if (masterSeed.length != 32) {
    throw ArgumentError.value(masterSeed, 'masterSeed', 'must be 32 bytes');
  }
  return hkdfSha256(
    ikm: masterSeed,
    salt: _be32(deviceId, 'deviceId'),
    info: 'PIN_FEISTEL_V1'.codeUnits,
    length: 32,
  );
}

/// `PinHash_8B = SHA-256(K_PIN || uint32_BE(C))[0..7]` (SPEC §2.3), where
/// [pin] is the 9-digit code. `pin_short_id` is its first 4 bytes.
Uint8List pinHash8(Uint8List kPin, String pin) {
  if (!RegExp(r'^[0-9]{9}$').hasMatch(pin)) {
    throw ArgumentError.value(pin, 'pin', 'must be 9 digits');
  }
  final digest = sha256.convert([...kPin, ..._be32(int.parse(pin), 'pin')]);
  return Uint8List.fromList(digest.bytes.sublist(0, 8));
}

/// `T = floor(unix_utc_seconds / 3600)`.
int hourFromUtc(DateTime time) {
  if (!time.isUtc) throw ArgumentError.value(time, 'time', 'must be UTC');
  final seconds = time.millisecondsSinceEpoch ~/ 1000;
  if (seconds < 0) throw ArgumentError.value(time, 'time', 'before 1970');
  return seconds ~/ 3600;
}

/// Offline Time-PIN: 30-bit balanced Feistel (15 + 15 bits, 6 rounds) with
/// cycle-walking into `0 .. 999,999,999` (SPEC §2.2). All hash inputs are
/// big-endian.
final class OfflinePinEngine {
  OfflinePinEngine({required Uint8List kPin})
    : _kPin = Uint8List.fromList(kPin) {
    if (kPin.length != 32) {
      throw ArgumentError.value(kPin, 'kPin', 'must be 32 bytes');
    }
  }

  static const rounds = 6;
  static const maxDurationHours = 672;
  static const _domain = 1000000000;
  static const _half = 0x7FFF;

  final Uint8List _kPin;

  /// Zero-padded 9-digit PIN. [deviceId] must be the one [kPin] was derived
  /// with. [durationHours] is `1..672` for [PinType.duration], else `0`.
  String generateOfflinePin({
    required int deviceId,
    required int startHourUtc,
    required int durationHours,
    required PinType type,
  }) {
    final c = encryptWithWalks(
      deviceId: deviceId,
      startHourUtc: startHourUtc,
      durationHours: durationHours,
      type: type,
    ).pin;
    return c.toString().padLeft(9, '0');
  }

  /// Same as [generateOfflinePin], plus how many full 6-round passes the
  /// cycle-walk needed (at least 1).
  @visibleForTesting
  ({int pin, int walks}) encryptWithWalks({
    required int deviceId,
    required int startHourUtc,
    required int durationHours,
    required PinType type,
  }) {
    _checkDuration(type, durationHours);
    final key = _tweakKey(deviceId, startHourUtc);
    final p =
        (durationHours << 19) |
        (type.code << 17) |
        _authTag(key, durationHours, type.code);
    var x = p;
    var walks = 0;
    do {
      x = _encrypt6(key, x);
      walks++;
    } while (x >= _domain);
    return (pin: x, walks: walks);
  }

  /// Reverses the cycle-walk and checks padding, type, duration and AuthTag.
  /// Returns null when [pin] is not a valid PIN for this device and hour.
  OfflinePinInfo? decodeOfflinePin({
    required int deviceId,
    required int startHourUtc,
    required String pin,
  }) {
    if (!RegExp(r'^[0-9]{9}$').hasMatch(pin)) return null;
    final key = _tweakKey(deviceId, startHourUtc);
    var x = int.parse(pin);
    do {
      x = _decrypt6(key, x);
    } while (x >= _domain);
    if (x >> 29 != 0) return null;
    final d = (x >> 19) & 0x3FF;
    final code = (x >> 17) & 0x3;
    if (code == 3) return null;
    final type = PinType.values.firstWhere((t) => t.code == code);
    final validD = type == PinType.duration
        ? d >= 1 && d <= maxDurationHours
        : d == 0;
    final tagDiff = (x & 0x1FFFF) ^ _authTag(key, d, code);
    if (!validD || tagDiff != 0) return null;
    return (type: type, durationHours: d);
  }

  // K_T = HMAC(K_PIN, "PIN_TWEAK" || uint32_BE(device_id) || uint32_BE(T))
  Hmac _tweakKey(int deviceId, int hour) {
    final kT = Hmac(sha256, _kPin).convert([
      ...'PIN_TWEAK'.codeUnits,
      ..._be32(deviceId, 'deviceId'),
      ..._be32(hour, 'startHourUtc'),
    ]);
    return Hmac(sha256, kT.bytes);
  }

  // AuthTag = HMAC(K_T, "AUTH" || uint16_BE(d) || uint8(type))[0..2] & 0x1FFFF
  static int _authTag(Hmac key, int d, int type) {
    final h = key.convert([0x41, 0x55, 0x54, 0x48, d >> 8, d & 0xFF, type]);
    return ((h.bytes[0] << 16) | (h.bytes[1] << 8) | h.bytes[2]) & 0x1FFFF;
  }

  // F_i(v) = HMAC(K_T, "F" || uint8(i) || uint16_BE(v))[0..1] & 0x7FFF
  static int _round(Hmac key, int i, int v) {
    final h = key.convert([0x46, i, v >> 8, v & 0xFF]).bytes;
    return ((h[0] << 8) | h[1]) & _half;
  }

  static int _encrypt6(Hmac key, int x) {
    var l = (x >> 15) & _half;
    var r = x & _half;
    for (var i = 0; i < rounds; i++) {
      if (i.isEven) {
        l ^= _round(key, i, r);
      } else {
        r ^= _round(key, i, l);
      }
    }
    return (l << 15) | r;
  }

  static int _decrypt6(Hmac key, int x) {
    var l = (x >> 15) & _half;
    var r = x & _half;
    for (var i = rounds - 1; i >= 0; i--) {
      if (i.isEven) {
        l ^= _round(key, i, r);
      } else {
        r ^= _round(key, i, l);
      }
    }
    return (l << 15) | r;
  }

  static void _checkDuration(PinType type, int hours) {
    if (type == PinType.duration) {
      RangeError.checkValueInInterval(
        hours,
        1,
        maxDurationHours,
        'durationHours',
      );
    } else if (hours != 0) {
      throw ArgumentError.value(hours, 'durationHours', 'must be 0 for $type');
    }
  }
}

Uint8List _be32(int value, String name) {
  RangeError.checkValueInInterval(value, 0, 0xFFFFFFFF, name);
  return Uint8List(4)..buffer.asByteData().setUint32(0, value);
}
