import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/transport/ble_unavailable_transport.dart';
import 'package:smart_lock_owner/transport/flutter_blue_lock_transport.dart';
import 'package:smart_lock_owner/app_setup.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/crypto/primitives.dart';
import 'package:smart_lock_owner/guests/encrypted_guest_storage.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

String _toHex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// A paired lock's seed: must never show up in logs, UI or files.
final _seed = Uint8List.fromList(List.generate(32, (i) => 100 + i));
const _deviceId = 0x0BADCAFE;

/// Every textual form of the seed we would worry about leaking.
List<String> get _seedForms => [
  _toHex(_seed),
  _toHex(_seed).toUpperCase(),
  base64Encode(_seed),
  _seed.join(', '),
];

/// Records everything passed to debugPrint while [body] runs.
Future<String> _captureLogs(Future<void> Function() body) async {
  final out = StringBuffer();
  final original = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) => out.writeln(message);
  try {
    await body();
  } finally {
    debugPrint = original;
  }
  return out.toString();
}

/// Secure storage that is not available (e.g. no keyring on Linux).
final class _BrokenSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => throw StateError('keyring locked');
  @override
  Future<void> write(String key, String value) async =>
      throw StateError('keyring locked');
  @override
  Future<void> delete(String key) async => throw StateError('keyring locked');
}

Future<void> _issue(GuestBook book, String name, String pin) => book.add(
  guestName: name,
  pin: pin,
  type: PinType.duration,
  startHourUtc: 499111,
  durationHours: 24,
  issuedAt: DateTime.utc(2026, 12, 9, 7, 25),
);

void main() {
  group('AES-GCM', () {
    test('matches NIST GCM test case 14 (AES-256)', () {
      final out = aesGcmEncrypt(
        key: Uint8List(32),
        nonce: Uint8List(12),
        plaintext: Uint8List(16),
      );
      expect(
        _toHex(out),
        'cea7403d4d606b6e074ec5d3baf39d18'
        'd0d1c8a799996bf0265b98b5d48ab919',
      );
      expect(
        aesGcmDecrypt(
          key: Uint8List(32),
          nonce: Uint8List(12),
          ciphertext: out,
        ),
        Uint8List(16),
      );
    });

    test('any altered byte, wrong key or wrong AAD is rejected', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(12, (i) => i));
      final sealed = aesGcmEncrypt(
        key: key,
        nonce: nonce,
        plaintext: utf8.encode('956481967'),
        aad: [1],
      );
      for (var i = 0; i < sealed.length; i++) {
        final bad = Uint8List.fromList(sealed)..[i] ^= 1;
        expect(
          () =>
              aesGcmDecrypt(key: key, nonce: nonce, ciphertext: bad, aad: [1]),
          throwsA(anything),
        );
      }
      final otherKey = Uint8List.fromList(key)..[0] ^= 1;
      expect(
        () => aesGcmDecrypt(
          key: otherKey,
          nonce: nonce,
          ciphertext: sealed,
          aad: [1],
        ),
        throwsA(anything),
      );
      expect(
        () =>
            aesGcmDecrypt(key: key, nonce: nonce, ciphertext: sealed, aad: [2]),
        throwsA(anything),
      );
    });
  });

  group('LockCredentials / CredentialStore', () {
    test('toString and errors never contain the seed', () {
      final creds = LockCredentials(deviceId: _deviceId, masterSeed: _seed);
      final text = '$creds';
      expect(text, contains('0BADCAFE'));
      expect(text, contains('<redacted>'));
      for (final form in _seedForms) {
        expect(text, isNot(contains(form)));
      }
      try {
        LockCredentials(deviceId: 1, masterSeed: _seed.sublist(1));
        fail('short seed accepted');
      } on ArgumentError catch (e) {
        for (final form in _seedForms) {
          expect('$e', isNot(contains(form.substring(0, 16))));
        }
      }
    });

    test('nothing stored means not paired', () async {
      expect(await CredentialStore(MemorySecretStore()).load(), isNull);
    });

    test('pairing is saved in secure storage and survives restart', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets)
          .savePairing(LockCredentials(deviceId: _deviceId, masterSeed: _seed));
      final loaded = await CredentialStore(secrets).load();
      expect(loaded!.deviceId, _deviceId);
      expect(loaded.masterSeed, _seed);
      expect(loaded.kPin, deriveKPin(_seed, _deviceId));

      await CredentialStore(secrets).forget();
      expect(await CredentialStore(secrets).load(), isNull);
    });

    test('a half-finished save loads as not paired', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets)
          .savePairing(LockCredentials(deviceId: _deviceId, masterSeed: _seed));
      // The seed is written first; the lock list is the commit.
      secrets.values.remove('locks.v2');
      expect(await CredentialStore(secrets).load(), isNull);
    });

    test('corrupt stored seed fails without echoing it', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets)
          .savePairing(LockCredentials(deviceId: _deviceId, masterSeed: _seed));
      final key = secrets.values.keys.firstWhere((k) => k.contains('seed'));
      // 31 bytes: valid base64, wrong length.
      secrets.values[key] = base64Encode(_seed.sublist(1));
      await expectLater(
        CredentialStore(secrets).load(),
        throwsA(
          isA<CredentialStoreException>().having(
            (e) => '$e',
            'message',
            isNot(contains(secrets.values[key]!)),
          ),
        ),
      );
    });

    test('guest-book key: 32 random bytes, created once', () async {
      final secrets = MemorySecretStore();
      final a = await CredentialStore(secrets).guestBookKey();
      final b = await CredentialStore(secrets).guestBookKey();
      expect(a, hasLength(32));
      expect(b, a);
      final other = await CredentialStore(MemorySecretStore()).guestBookKey();
      expect(other, isNot(a));
    });
  });

  group('encrypted issued_pins.json', () {
    final key = Uint8List.fromList(List.generate(32, (i) => 7 * i));
    final kPin = deriveKPin(
      MockLockTransport.demoMasterSeed,
      MockLockTransport.demoDeviceId,
    );

    test('file holds no PIN, name or short id; book round-trips', () async {
      final file = MemoryGuestStorage();
      final book = GuestBook(
        kPin: kPin,
        storage: EncryptedGuestStorage(file, key),
      );
      await _issue(book, 'Anh Minh', '956481967');
      final onDisk = file.data!;
      expect(onDisk, isNot(contains('956481967')));
      expect(onDisk, isNot(contains('Anh Minh')));
      expect(onDisk, isNot(contains(GuestBook.shortIdOf(kPin, '956481967'))));
      final envelope = jsonDecode(onDisk) as Map<String, dynamic>;
      expect(envelope['v'], 1);
      expect(envelope['alg'], 'AES-256-GCM');

      final reloaded = GuestBook(
        kPin: kPin,
        storage: EncryptedGuestStorage(file, key),
      );
      await reloaded.load();
      expect(reloaded.pins.single.guestName, 'Anh Minh');
      expect(reloaded.pins.single.pin, '956481967');
    });

    test('every write uses a fresh nonce', () async {
      final file = MemoryGuestStorage();
      final storage = EncryptedGuestStorage(file, key);
      await storage.write('[]');
      final first = file.data;
      await storage.write('[]');
      expect(file.data, isNot(first));
      expect(await storage.read(), '[]');
    });

    test('wrong key or altered file: empty book, nothing leaked', () async {
      final file = MemoryGuestStorage();
      await _issue(
        GuestBook(kPin: kPin, storage: EncryptedGuestStorage(file, key)),
        'Anh Minh',
        '956481967',
      );
      final wrongKey = Uint8List.fromList(key)..[0] ^= 1;
      final envelope = jsonDecode(file.data!) as Map<String, dynamic>;
      final data = base64Decode(envelope['data'] as String)..[0] ^= 1;
      final altered = jsonEncode({...envelope, 'data': base64Encode(data)});

      for (final (storageKey, contents) in [
        (wrongKey, file.data!),
        (key, altered),
      ]) {
        final storage = EncryptedGuestStorage(
          MemoryGuestStorage(contents),
          storageKey,
        );
        await expectLater(
          storage.read(),
          throwsA(isA<GuestBookCryptoException>()),
        );
        final book = GuestBook(kPin: kPin, storage: storage);
        final logs = await _captureLogs(book.load);
        expect(book.pins, isEmpty);
        expect(logs, isNot(contains('956481967')));
        expect(logs, isNot(contains('Anh Minh')));
      }
    });

    test('an old plaintext book is encrypted on first read', () async {
      final legacy = MemoryGuestStorage();
      await _issue(
        GuestBook(kPin: kPin, storage: legacy),
        'Chị Lan',
        '503215314',
      );
      expect(legacy.data, contains('503215314')); // Plaintext, as before.

      final book = GuestBook(
        kPin: kPin,
        storage: EncryptedGuestStorage(legacy, key),
      );
      await book.load();
      expect(book.pins.single.guestName, 'Chị Lan');
      expect(legacy.data, isNot(contains('503215314')));
      expect(legacy.data, isNot(contains('Chị Lan')));
    });

    test('unreadable plaintext is not quoted in the log', () async {
      final book = GuestBook(
        kPin: kPin,
        storage: MemoryGuestStorage('[{"pin":"956481967", broken'),
      );
      final logs = await _captureLogs(book.load);
      expect(book.pins, isEmpty);
      expect(logs, isNot(contains('956481967')));
    });
  });

  group('loadAppSetup', () {
    test('not paired: simulation mode with the demo seed', () async {
      final setup = await loadAppSetup(
        secrets: MemorySecretStore(),
        guestFile: MemoryGuestStorage(),
      );
      expect(setup.simulation, isTrue);
      expect(setup.deviceId, MockLockTransport.demoDeviceId);
      expect(setup.transport, isA<MockLockTransport>());
      expect(
        setup.pinEngine.generateOfflinePin(
          deviceId: setup.deviceId,
          startHourUtc: 499111,
          durationHours: 24,
          type: PinType.duration,
        ),
        '956481967', // Same as the demo vectors.
      );
    });

    test('paired: stored seed and device id replace the demo', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets)
          .savePairing(LockCredentials(deviceId: _deviceId, masterSeed: _seed));
      final file = MemoryGuestStorage();
      late AppSetup setup;
      final logs = await _captureLogs(() async {
        setup = await loadAppSetup(secrets: secrets, guestFile: file);
      });
      expect(setup.simulation, isFalse);
      expect(setup.deviceId, _deviceId);
      expect(setup.transport, isA<FlutterBlueLockTransport>());
      final pin = setup.pinEngine.generateOfflinePin(
        deviceId: _deviceId,
        startHourUtc: 499111,
        durationHours: 24,
        type: PinType.duration,
      );
      final expected = OfflinePinEngine(kPin: deriveKPin(_seed, _deviceId))
          .generateOfflinePin(
            deviceId: _deviceId,
            startHourUtc: 499111,
            durationHours: 24,
            type: PinType.duration,
          );
      expect(pin, expected);
      expect(pin, isNot('956481967'));

      await _issue(setup.guestBook, 'Anh Minh', pin);
      expect(file.data, isNot(contains(pin)));
      for (final form in _seedForms) {
        expect(logs, isNot(contains(form)));
        expect(file.data, isNot(contains(form)));
      }
    });

    test('secure storage unavailable: simulation, book kept in memory, '
        'never written in clear', () async {
      final file = MemoryGuestStorage();
      late AppSetup setup;
      await _captureLogs(() async {
        setup = await loadAppSetup(secrets: _BrokenSecrets(), guestFile: file);
      });
      expect(setup.simulation, isTrue);
      await _issue(setup.guestBook, 'Anh Minh', '956481967');
      expect(file.data, isNull);
    });
  });

  testWidgets('paired app: badge says paired, seed is nowhere in the UI', (
    tester,
  ) async {
    final secrets = MemorySecretStore();
    await CredentialStore(secrets)
        .savePairing(LockCredentials(deviceId: _deviceId, masterSeed: _seed));
    final setup = (await tester.runAsync(
      () => loadAppSetup(secrets: secrets, guestFile: MemoryGuestStorage()),
    ))!;
    expect(setup.transport, isA<FlutterBlueLockTransport>());
    await tester.pumpWidget(
      OwnerApp(
        // The lock is out of reach: no BLE plugin under test.
        transport: const BleUnavailableTransport(),
        pinEngine: setup.pinEngine,
        deviceId: setup.deviceId,
        guestBook: setup.guestBook,
        simulation: setup.simulation,
        clock: () => DateTime.utc(2026, 12, 9, 7, 25),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Đã ghép đôi'), findsOneWidget);
    expect(find.text('Chế độ demo'), findsNothing);

    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    // Lock unreachable: an error card, not demo records.
    expect(find.text('Không tải được nhật ký.'), findsOneWidget);
    expect(find.text('Thử sửa nhật ký'), findsNothing);

    final shown = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
        .join('\n');
    for (final form in _seedForms) {
      expect(shown, isNot(contains(form)));
    }
  });
}
