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

/// AES-GCM with a 128-bit tag appended to the ciphertext. [key] is 16 or
/// 32 bytes, [nonce] 12 bytes and must never repeat under the same key.
Uint8List aesGcmEncrypt({
  required Uint8List key,
  required Uint8List nonce,
  required List<int> plaintext,
  List<int> aad = const [],
}) => _aesGcm(true, key, nonce, plaintext, aad);

/// Inverse of [aesGcmEncrypt]. Throws [InvalidCipherTextException] if the
/// key is wrong or any byte (ciphertext, tag, nonce, [aad]) was altered.
Uint8List aesGcmDecrypt({
  required Uint8List key,
  required Uint8List nonce,
  required List<int> ciphertext,
  List<int> aad = const [],
}) => _aesGcm(false, key, nonce, ciphertext, aad);

Uint8List _aesGcm(
  bool encrypt,
  Uint8List key,
  Uint8List nonce,
  List<int> data,
  List<int> aad,
) {
  if (key.length != 16 && key.length != 32) {
    throw ArgumentError('AES-GCM key must be 16 or 32 bytes');
  }
  if (nonce.length != 12) throw ArgumentError('AES-GCM nonce must be 12 bytes');
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      encrypt,
      AEADParameters(KeyParameter(key), 128, nonce, Uint8List.fromList(aad)),
    );
  return cipher.process(Uint8List.fromList(data));
}
