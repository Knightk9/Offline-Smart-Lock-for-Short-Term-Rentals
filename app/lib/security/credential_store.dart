import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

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

/// A lock this phone is paired with, as listed on the Khóa tab. No secrets:
/// the seed is read with [CredentialStore.loadLock].
@immutable
final class PairedLock {
  const PairedLock({
    required this.deviceId,
    required this.name,
    this.lockId,
    this.simulated = false,
  });

  factory PairedLock._fromJson(Map<String, dynamic> json) => PairedLock(
    deviceId: json['id'] as int,
    name: json['name'] as String,
    lockId: json['lockId'] as String?,
    simulated: json['mock'] as bool? ?? false,
  );

  final int deviceId;

  /// Owner-chosen name; starts as the advertised name (`SLOCK-…`).
  final String name;

  /// BLE remote id (MAC on Android, UUID on iOS), to reconnect without a
  /// scan. Null for locks paired before it was stored.
  final String? lockId;

  /// Paired with the in-app mock lock.
  final bool simulated;

  PairedLock _withName(String name) => PairedLock(
    deviceId: deviceId,
    name: name,
    lockId: lockId,
    simulated: simulated,
  );

  Map<String, dynamic> _toJson() => {
    'id': deviceId,
    'name': name,
    if (lockId != null) 'lockId': lockId,
    if (simulated) 'mock': true,
  };

  @override
  String toString() => 'PairedLock($name, 0x${deviceId.toRadixString(16)})';
}

/// Pairing data for every paired lock, and the guest-book key, kept in
/// secure storage.
///
/// Layout (v2): one `lock.<device_id hex>.master_seed.v2` per lock, the
/// list `locks.v2` (JSON, no secrets) and `locks.active.v2`. A lock is
/// paired once it is in the list and its seed is readable. The seed is
/// written before the list when pairing and deleted before it when
/// unpairing: a half-finished save or delete never shows a lock without its
/// seed, and a failed delete leaves the lock fully paired. The single-lock
/// v1 keys are moved over on first read.
final class CredentialStore {
  CredentialStore(this._secrets, {Random? random})
    : _random = random ?? Random.secure();

  final SecretStore _secrets;
  final Random _random;

  static const _indexKey = 'locks.v2';
  static const _activeKey = 'locks.active.v2';
  static String _seedKey(int deviceId) =>
      'lock.${deviceId.toRadixString(16).padLeft(8, '0')}.master_seed.v2';

  // v1: one lock only.
  static const _v1SeedKey = 'lock.master_seed.v1';
  static const _v1DeviceKey = 'lock.device_id.v1';
  static const _v1SourceKey = 'lock.source.v1';
  static const _v1MockSource = 'mock';

  static const _guestBookKey = 'guest_book.key.v1';
  static const guestBookKeyLength = 32; // AES-256
  static const maxNameLength = 32;

  /// Every paired lock, oldest pairing first.
  Future<List<PairedLock>> pairedLocks() async {
    final all = await _index();
    final out = <PairedLock>[];
    for (final lock in all) {
      if (await _secrets.read(_seedKey(lock.deviceId)) != null) out.add(lock);
    }
    return List.unmodifiable(out);
  }

  /// The lock the app works with, if any: the chosen one, else the first.
  Future<int?> activeDeviceId() async {
    final locks = await pairedLocks();
    if (locks.isEmpty) return null;
    final stored = int.tryParse(await _secrets.read(_activeKey) ?? '');
    return locks.any((l) => l.deviceId == stored)
        ? stored
        : locks.first.deviceId;
  }

  /// The active lock, or null if this phone has not paired yet.
  Future<LockCredentials?> load() async {
    final id = await activeDeviceId();
    return id == null ? null : loadLock(id);
  }

  /// Seed and device id of one paired lock; null if it is not paired.
  Future<LockCredentials?> loadLock(int deviceId) async {
    PairedLock? lock;
    for (final l in await _index()) {
      if (l.deviceId == deviceId) lock = l;
    }
    if (lock == null) return null;
    final seed = await _secrets.read(_seedKey(deviceId));
    if (seed == null) return null;
    try {
      return LockCredentials(
        deviceId: deviceId,
        masterSeed: base64Decode(seed),
        simulated: lock.simulated,
      );
    } on Object {
      // Do not chain the cause: it could echo the stored value.
      throw const CredentialStoreException('Stored pairing data is invalid');
    }
  }

  /// Called once pairing succeeds (after RESP_PROVISION_SEED). Adds the lock
  /// (or replaces the seed of a lock paired again, keeping its name) and
  /// makes it the active one. The seed is written before the list.
  Future<void> savePairing(
    LockCredentials credentials, {
    String? name,
    String? lockId,
  }) async {
    final index = [...await _index()];
    final at = index.indexWhere((l) => l.deviceId == credentials.deviceId);
    final old = at < 0 ? null : index[at];
    final lock = PairedLock(
      deviceId: credentials.deviceId,
      name: old?.name ?? _cleanName(name) ?? 'Khóa ${credentials.deviceIdHex}',
      lockId: lockId ?? old?.lockId,
      simulated: credentials.simulated,
    );
    await _secrets.write(
      _seedKey(credentials.deviceId),
      base64Encode(credentials._seed),
    );
    if (at < 0) {
      index.add(lock);
    } else {
      index[at] = lock;
    }
    await _writeIndex(index);
    await _secrets.write(_activeKey, credentials.deviceId.toString());
  }

  /// Makes [deviceId] the lock the app works with.
  Future<void> setActive(int deviceId) async {
    if (!(await pairedLocks()).any((l) => l.deviceId == deviceId)) {
      throw ArgumentError.value(deviceId, 'deviceId', 'not paired');
    }
    await _secrets.write(_activeKey, deviceId.toString());
  }

  /// Renames a paired lock. [name] is trimmed and must not be empty.
  Future<void> rename(int deviceId, String name) async {
    final clean = _cleanName(name);
    if (clean == null) throw ArgumentError.value(name, 'name', 'empty');
    final index = [...await _index()];
    final at = index.indexWhere((l) => l.deviceId == deviceId);
    if (at < 0) throw ArgumentError.value(deviceId, 'deviceId', 'not paired');
    index[at] = index[at]._withName(clean);
    await _writeIndex(index);
  }

  /// Unpairs [deviceId] (default: the active lock): deletes its seed, then
  /// takes it off the list. The guest-book key stays, so the (encrypted)
  /// guest list survives re-pairing.
  Future<void> forget([int? deviceId]) async {
    final id = deviceId ?? await activeDeviceId();
    if (id == null) return;
    final index = await _index();
    await _secrets.delete(_seedKey(id));
    await _writeIndex([
      for (final l in index)
        if (l.deviceId != id) l,
    ]);
    final active = int.tryParse(await _secrets.read(_activeKey) ?? '');
    if (active == id) await _secrets.delete(_activeKey);
  }

  static String? _cleanName(String? name) {
    final t = name?.trim() ?? '';
    if (t.isEmpty) return null;
    return t.length <= maxNameLength ? t : t.substring(0, maxNameLength);
  }

  Future<void> _writeIndex(List<PairedLock> locks) => _secrets.write(
    _indexKey,
    jsonEncode([for (final l in locks) l._toJson()]),
  );

  /// The stored list, after moving a v1 pairing over if there is one.
  Future<List<PairedLock>> _index() async {
    final text = await _secrets.read(_indexKey);
    if (text == null) return _migrateV1();
    try {
      return [
        for (final e in jsonDecode(text) as List)
          PairedLock._fromJson(e as Map<String, dynamic>),
      ];
    } on Object {
      throw const CredentialStoreException('Stored lock list is invalid');
    }
  }

  Future<List<PairedLock>> _migrateV1() async {
    final seed = await _secrets.read(_v1SeedKey);
    final device = await _secrets.read(_v1DeviceKey);
    if (seed == null || device == null) return const [];
    final LockCredentials credentials;
    try {
      credentials = LockCredentials(
        deviceId: int.parse(device),
        masterSeed: base64Decode(seed),
        simulated: await _secrets.read(_v1SourceKey) == _v1MockSource,
      );
    } on Object {
      throw const CredentialStoreException('Stored pairing data is invalid');
    }
    // Written directly: savePairing would read the (still missing) list
    // and migrate again.
    await _secrets.write(
      _seedKey(credentials.deviceId),
      base64Encode(credentials._seed),
    );
    await _writeIndex([
      PairedLock(
        deviceId: credentials.deviceId,
        name: 'Khóa ${credentials.deviceIdHex}',
        simulated: credentials.simulated,
      ),
    ]);
    await _secrets.write(_activeKey, credentials.deviceId.toString());
    await _secrets.delete(_v1DeviceKey);
    await _secrets.delete(_v1SeedKey);
    await _secrets.delete(_v1SourceKey);
    return _index();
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
