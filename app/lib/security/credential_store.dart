import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/offline_pin.dart';
import 'secret_store.dart';

/// Result of pairing with a lock (SPEC §2.1): its `device_id` and the
/// 32-byte `master_seed`. [toString] never shows the seed.
final class LockCredentials {
  LockCredentials({
    required this.deviceId,
    required Uint8List masterSeed,
    this.simulated = false,
  }) : _seed = Uint8List.fromList(masterSeed) {
    if (masterSeed.length != seedLength) {
      throw ArgumentError('master_seed must be $seedLength bytes');
    }
    if (deviceId < 0 || deviceId > 0xFFFFFFFF) {
      throw ArgumentError('device_id must fit in 32 bits');
    }
  }

  static const seedLength = 32;

  final int deviceId;
  final Uint8List _seed;

  /// Paired with the in-app mock lock, not a real one. Such a pairing is
  /// restored onto the mock after a restart and is undone without
  /// `CMD_UNPAIR`.
  final bool simulated;

  /// A copy, for key derivation only (K_PIN now; K_ENC / K_MAC with BLE).
  /// Never display or log it.
  Uint8List get masterSeed => Uint8List.fromList(_seed);

  Uint8List get kPin => deriveKPin(_seed, deviceId);

  String get deviceIdHex =>
      deviceId.toRadixString(16).toUpperCase().padLeft(8, '0');

  @override
  String toString() =>
      'LockCredentials(deviceId: 0x$deviceIdHex, masterSeed: <redacted>'
      '${simulated ? ', simulated' : ''})';
}

/// Stored secrets could not be used. The message never contains them.
final class CredentialStoreException implements Exception {
  const CredentialStoreException(this.message);
  final String message;

  @override
  String toString() => 'CredentialStoreException: $message';
}

/// Pairing data and the guest-book key, kept in secure storage.
final class CredentialStore {
  CredentialStore(this._secrets, {Random? random})
    : _random = random ?? Random.secure();

  final SecretStore _secrets;
  final Random _random;

  static const _seedKey = 'lock.master_seed.v1';
  static const _deviceKey = 'lock.device_id.v1';
  static const _sourceKey = 'lock.source.v1';
  static const _mockSource = 'mock';
  static const _guestBookKey = 'guest_book.key.v1';
  static const guestBookKeyLength = 32; // AES-256

  /// The paired lock, or null if this phone has not paired yet.
  Future<LockCredentials?> load() async {
    final seed = await _secrets.read(_seedKey);
    final device = await _secrets.read(_deviceKey);
    if (seed == null || device == null) return null;
    final source = await _secrets.read(_sourceKey);
    try {
      return LockCredentials(
        deviceId: int.parse(device),
        masterSeed: base64Decode(seed),
        simulated: source == _mockSource,
      );
    } on Object {
      // Do not chain the cause: it could echo the stored value.
      throw const CredentialStoreException('Stored pairing data is invalid');
    }
  }

  /// Called once pairing succeeds (after RESP_PROVISION_SEED). The device
  /// id is written last, so a half-finished save loads as "not paired".
  Future<void> savePairing(LockCredentials credentials) async {
    await _secrets.delete(_deviceKey);
    await _secrets.write(_seedKey, base64Encode(credentials._seed));
    if (credentials.simulated) {
      await _secrets.write(_sourceKey, _mockSource);
    } else {
      await _secrets.delete(_sourceKey);
    }
    await _secrets.write(_deviceKey, credentials.deviceId.toString());
  }

  /// Unpair: removes the seed, device id and mock flag. The guest-book key
  /// stays, so the (encrypted) guest list survives re-pairing.
  Future<void> forget() async {
    await _secrets.delete(_deviceKey);
    await _secrets.delete(_seedKey);
    await _secrets.delete(_sourceKey);
  }

  /// AES-256 key for the guest book, created on first use.
  Future<Uint8List> guestBookKey() async {
    final stored = await _secrets.read(_guestBookKey);
    if (stored != null) {
      final Uint8List key;
      try {
        key = base64Decode(stored);
      } on Object {
        throw const CredentialStoreException(
          'Stored guest-book key is invalid',
        );
      }
      if (key.length != guestBookKeyLength) {
        throw const CredentialStoreException(
          'Stored guest-book key is invalid',
        );
      }
      return key;
    }
    final key = Uint8List.fromList(
      List.generate(guestBookKeyLength, (_) => _random.nextInt(256)),
    );
    await _secrets.write(_guestBookKey, base64Encode(key));
    return key;
  }
}
