import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/primitives.dart';
import 'guest_book.dart';

/// The guest book could not be decrypted (wrong key or altered file). The
/// message never includes the file's contents.
final class GuestBookCryptoException implements Exception {
  const GuestBookCryptoException(this.message);
  final String message;

  @override
  String toString() => 'GuestBookCryptoException: $message';
}

/// Encrypts the guest book with AES-256-GCM before it reaches [inner]
/// (normally `issued_pins.json`). The key lives in secure storage.
///
/// On disk: `{"v":1,"alg":"AES-256-GCM","nonce":<b64 12B>,"data":<b64>}`,
/// where data is ciphertext || 16-byte tag. A fresh random nonce is used for
/// every write. A plaintext book from an older version is encrypted in
/// place the first time it is read.
final class EncryptedGuestStorage implements GuestStorage {
  EncryptedGuestStorage(this.inner, Uint8List key, {Random? random})
    : _key = Uint8List.fromList(key),
      _random = random ?? Random.secure() {
    if (key.length != 32) {
      throw ArgumentError('Guest-book key must be 32 bytes');
    }
  }

  final GuestStorage inner;
  final Uint8List _key;
  final Random _random;

  static const version = 1;
  static const _alg = 'AES-256-GCM';
  static final _aad = utf8.encode('smart_lock.issued_pins.v1');

  @override
  Future<String?> read() async {
    final text = await inner.read();
    if (text == null) return null;
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const GuestBookCryptoException('Guest book file is unreadable');
    }
    if (json is List) {
      // Legacy plaintext book: encrypt it now so PINs stop sitting in clear.
      await write(text);
      return text;
    }
    if (json is! Map ||
        json['v'] != version ||
        json['alg'] != _alg ||
        json['nonce'] is! String ||
        json['data'] is! String) {
      throw const GuestBookCryptoException('Unknown guest book format');
    }
    try {
      final plain = aesGcmDecrypt(
        key: _key,
        nonce: base64Decode(json['nonce'] as String),
        ciphertext: base64Decode(json['data'] as String),
        aad: _aad,
      );
      return utf8.decode(plain);
    } on Object {
      throw const GuestBookCryptoException(
        'Guest book could not be decrypted (wrong key or altered file)',
      );
    }
  }

  @override
  Future<void> write(String data) async {
    final nonce = Uint8List.fromList(
      List.generate(12, (_) => _random.nextInt(256)),
    );
    final sealed = aesGcmEncrypt(
      key: _key,
      nonce: nonce,
      plaintext: utf8.encode(data),
      aad: _aad,
    );
    await inner.write(
      jsonEncode({
        'v': version,
        'alg': _alg,
        'nonce': base64Encode(nonce),
        'data': base64Encode(sealed),
      }),
    );
  }
}
