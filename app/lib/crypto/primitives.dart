import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// SHA-256 of [data].
Uint8List sha256(List<int> data) =>
    SHA256Digest().process(Uint8List.fromList(data));

/// HMAC-SHA256 keyed with [key]. Reuse one instance for many messages.
final class HmacSha256 {
  HmacSha256(List<int> key)
    : _mac = HMac(SHA256Digest(), 64)
        ..init(KeyParameter(Uint8List.fromList(key)));

  final HMac _mac;

  Uint8List convert(List<int> data) {
    _mac.reset();
    return _mac.process(Uint8List.fromList(data));
  }
}

/// HKDF-SHA256 (RFC 5869).
Uint8List hkdfSha256({
  required List<int> ikm,
  required List<int> salt,
  required List<int> info,
  required int length,
}) {
  RangeError.checkValueInInterval(length, 1, 255 * 32, 'length');
  final out = Uint8List(length);
  HKDFKeyDerivator(SHA256Digest())
    ..init(
      HkdfParameters(
        Uint8List.fromList(ikm),
        length,
        Uint8List.fromList(salt),
        Uint8List.fromList(info),
      ),
    )
    ..deriveKey(null, 0, out, 0);
  return out;
}
