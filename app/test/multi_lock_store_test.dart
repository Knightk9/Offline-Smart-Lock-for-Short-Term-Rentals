// Several paired locks: CredentialStore v2 and per-lock guest books.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';

Uint8List _seed(int b) => Uint8List.fromList(List.filled(32, b));
LockCredentials _lock(int id, {int seed = 1, bool mock = false}) =>
    LockCredentials(deviceId: id, masterSeed: _seed(seed), simulated: mock);

/// Secure storage whose deletes fail (e.g. a locked keyring).
final class _NoDelete implements SecretStore {
  final inner = MemorySecretStore();
  @override
  Future<String?> read(String key) => inner.read(key);
  @override
  Future<void> write(String key, String value) => inner.write(key, value);
  @override
  Future<void> delete(String key) async => throw StateError('no delete');
}

void main() {
  group('CredentialStore with several locks', () {
    test('each pairing is added and becomes the active lock', () async {
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(_lock(1), name: 'SLOCK-0001', lockId: 'AA');
      await store.savePairing(_lock(2, seed: 2), name: 'SLOCK-0002');
      final locks = await store.pairedLocks();
      expect(locks.map((l) => l.deviceId), [1, 2]);
      expect(locks.map((l) => l.name), ['SLOCK-0001', 'SLOCK-0002']);
      expect(locks.first.lockId, 'AA');
      expect(await store.activeDeviceId(), 2);
      expect((await store.load())!.masterSeed, _seed(2));
      expect((await store.loadLock(1))!.masterSeed, _seed(1));
    });

    test('the active lock survives a restart and can be changed', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets).savePairing(_lock(1));
      await CredentialStore(secrets).savePairing(_lock(2));
      await CredentialStore(secrets).setActive(1);
      expect((await CredentialStore(secrets).load())!.deviceId, 1);
      await expectLater(
        CredentialStore(secrets).setActive(9),
        throwsArgumentError,
      );
    });

    test('rename trims, refuses empty names, keeps the seed', () async {
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(_lock(1), name: 'SLOCK-0001');
      await store.rename(1, '  Cửa trước  ');
      expect((await store.pairedLocks()).single.name, 'Cửa trước');
      await expectLater(store.rename(1, '   '), throwsArgumentError);
      await store.rename(1, 'x' * 40);
      expect((await store.pairedLocks()).single.name, hasLength(32));
      expect((await store.load())!.masterSeed, _seed(1));
    });

    test(
      'pairing the same lock again keeps the name the owner chose',
      () async {
        final store = CredentialStore(MemorySecretStore());
        await store.savePairing(_lock(1), name: 'SLOCK-0001');
        await store.rename(1, 'Phòng 2');
        await store.savePairing(_lock(1, seed: 7), name: 'SLOCK-0001');
        final locks = await store.pairedLocks();
        expect(locks.single.name, 'Phòng 2');
        expect((await store.load())!.masterSeed, _seed(7));
      },
    );

    test('forgetting one lock keeps the others; the active one moves to the '
        'first left', () async {
      final secrets = MemorySecretStore();
      final store = CredentialStore(secrets);
      await store.savePairing(_lock(1));
      await store.savePairing(_lock(2));
      await store.savePairing(_lock(3));
      await store.forget(1); // not active
      expect(await store.activeDeviceId(), 3);
      await store.forget(); // the active one
      expect((await store.pairedLocks()).map((l) => l.deviceId), [2]);
      expect(await store.activeDeviceId(), 2);
      await store.forget(2);
      expect(await store.load(), isNull);
      expect(secrets.values.keys.where((k) => k.contains('seed')), isEmpty);
    });

    test('a failed delete leaves the lock paired', () async {
      final secrets = _NoDelete();
      final store = CredentialStore(secrets);
      await store.savePairing(_lock(1));
      await expectLater(store.forget(1), throwsStateError);
      expect((await store.pairedLocks()).single.deviceId, 1);
    });

    test('a list entry without its seed is not paired', () async {
      final secrets = MemorySecretStore();
      final store = CredentialStore(secrets);
      await store.savePairing(_lock(1));
      await store.savePairing(_lock(2));
      secrets.values.removeWhere((k, _) => k.startsWith('lock.00000002'));
      expect((await store.pairedLocks()).map((l) => l.deviceId), [1]);
      expect(await store.activeDeviceId(), 1);
      expect(await store.loadLock(2), isNull);
    });

    test('the mock flag is kept per lock', () async {
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(_lock(1, mock: true));
      await store.savePairing(_lock(2));
      expect((await store.loadLock(1))!.simulated, isTrue);
      expect((await store.loadLock(2))!.simulated, isFalse);
    });

    test('a v1 single-lock pairing is moved to v2 on first read', () async {
      final secrets = MemorySecretStore();
      await secrets.write('lock.master_seed.v1', base64Encode(_seed(5)));
      await secrets.write('lock.device_id.v1', '${0x28A1B2C3}');
      await secrets.write('lock.source.v1', 'mock');
      final store = CredentialStore(secrets);
      final loaded = await store.load();
      expect(loaded!.deviceId, 0x28A1B2C3);
      expect(loaded.masterSeed, _seed(5));
      expect(loaded.simulated, isTrue);
      expect((await store.pairedLocks()).single.name, 'Khóa 28A1B2C3');
      expect(secrets.values.keys.where((k) => k.endsWith('.v1')), isEmpty);
    });

    test('a corrupt v1 pairing fails without echoing it', () async {
      final secrets = MemorySecretStore();
      await secrets.write('lock.master_seed.v1', base64Encode(_seed(5)));
      await secrets.write('lock.device_id.v1', 'not a number');
      await expectLater(
        CredentialStore(secrets).load(),
        throwsA(isA<CredentialStoreException>()),
      );
    });

    test('names and ids are listed, never the seed', () async {
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(_lock(1, seed: 0xAB), name: 'A');
      final text = '${await store.pairedLocks()}';
      expect(text, isNot(contains('ab' * 4)));
      expect(text, isNot(contains(base64Encode(_seed(0xAB)))));
    });
  });

  group('guest book per lock', () {
    final kA = deriveKPin(_seed(1), 1);
    final kB = deriveKPin(_seed(2), 2);
    String pinFor(Uint8List kPin, int id) => OfflinePinEngine(kPin: kPin)
        .generateOfflinePin(
          deviceId: id,
          startHourUtc: 500000,
          durationHours: 24,
          type: PinType.duration,
        );
    Future<IssuedPin> add(GuestBook b, String name, String pin) => b.add(
      guestName: name,
      pin: pin,
      type: PinType.duration,
      startHourUtc: 500000,
      durationHours: 24,
      issuedAt: DateTime.utc(2027),
    );

    test('one file, each lock sees only its own PINs', () async {
      final storage = MemoryGuestStorage();
      final a = GuestBook(kPin: kA, storage: storage);
      await a.load();
      await add(a, 'An', pinFor(kA, 1));

      final b = GuestBook(kPin: kB, storage: storage);
      await b.load();
      expect(b.pins, isEmpty);
      await add(b, 'Bình', pinFor(kB, 2));

      await a.load();
      expect(a.pins.map((p) => p.guestName), ['An']);
      await b.load();
      expect(b.pins.map((p) => p.guestName), ['Bình']);
      expect((jsonDecode(storage.data!) as List), hasLength(2));
    });

    test('revoking on one lock leaves the same PIN text on another lock '
        'alone', () async {
      final storage = MemoryGuestStorage();
      final pin = pinFor(kA, 1);
      final a = GuestBook(kPin: kA, storage: storage);
      await a.load();
      await add(a, 'An', pin);
      final b = GuestBook(kPin: kB, storage: storage);
      await b.load();
      await add(b, 'Bình', pin); // same digits, B's own PIN record
      await b.markRevoked(pin);
      expect(b.pins.single.revoked, isTrue);
      await a.load();
      expect(a.pins.single.revoked, isFalse);
    });
  });
}
