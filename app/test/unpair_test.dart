import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/transport/flutter_blue_lock_transport.dart';
import 'package:smart_lock_owner/app_setup.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/pairing/pairing_service.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/ble_unavailable_transport.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

const _setupLockId = '24:6F:28:A1:B2:C3';
const _setupDeviceId = 0x28A1B2C3;
final _realSeed = Uint8List.fromList(List.generate(32, (i) => 0x40 + i));

/// Secure storage whose deletes fail (e.g. a locked keyring).
final class _NoDeleteSecretStore implements SecretStore {
  final _inner = MemorySecretStore();
  @override
  Future<String?> read(String key) => _inner.read(key);
  @override
  Future<void> write(String key, String value) => _inner.write(key, value);
  @override
  Future<void> delete(String key) async =>
      throw StateError('secure storage delete failed');
}

/// Records the `CMD_UNPAIR` frame on its way to the mock lock.
final class _UnpairSpy implements LockTransport {
  _UnpairSpy(this.inner);
  final MockLockTransport inner;
  final hellos = <LockHello>[];
  Uint8List? sent;

  @override
  Future<LockHello> hello() async {
    final h = await inner.hello();
    hellos.add(h);
    return h;
  }

  @override
  Future<Uint8List> command(Uint8List frame) => inner.command(frame);
  @override
  Future<List<DiscoveredLock>> scanLocks() => inner.scanLocks();
  @override
  Future<void> bond(String lockId) => inner.bond(lockId);
  @override
  Future<ProvisionSeed> provisionInit(String lockId) =>
      inner.provisionInit(lockId);
  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) =>
      inner.provisionConfirm(lockId, frame);
  @override
  Future<Uint8List> unpair(Uint8List frame) {
    sent = frame;
    return inner.unpair(frame);
  }
}

Future<bool> _inSetup(LockTransport t) async =>
    (await t.scanLocks()).firstWhere((l) => l.id == _setupLockId).inSetupMode;

OwnerApp _app({
  required LockTransport transport,
  required SecretStore secrets,
  bool simulation = true,
  LockCredentials? paired,
}) {
  final kPin =
      paired?.kPin ??
      deriveKPin(
        MockLockTransport.demoMasterSeed,
        MockLockTransport.demoDeviceId,
      );
  return OwnerApp(
    transport: transport,
    pinEngine: OfflinePinEngine(kPin: kPin),
    deviceId: paired?.deviceId ?? MockLockTransport.demoDeviceId,
    guestBook: GuestBook(kPin: kPin, storage: MemoryGuestStorage()),
    credentialStore: CredentialStore(secrets),
    simulation: simulation,
    clock: () => DateTime.utc(2026, 12, 9, 7, 25),
  );
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openPairingTab(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.bluetooth_rounded));
  await tester.pumpAndSettle();
}

Future<void> _pairSetupLockInUi(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('scan-locks')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('lock-$_setupLockId')));
  await tester.pumpAndSettle();
  final submit = find.byKey(const ValueKey('pair-submit'));
  await tester.ensureVisible(submit);
  await tester.pumpAndSettle();
  await tester.tap(submit);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.enterText(find.byKey(const ValueKey('os-passkey')), '482915');
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('os-pair-ok')));
  await tester.pumpAndSettle();
}

Future<void> _tapUnpair(WidgetTester tester, {required bool confirm}) async {
  final button = find.byKey(const ValueKey('unpair-28A1B2C3'));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('unpair-dialog')), findsOneWidget);
  await tester.tap(
    find.byKey(ValueKey(confirm ? 'unpair-confirm' : 'unpair-cancel')),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('mock-pairing flag', () {
    test('pairing with the mock lock is stored as simulated and restored '
        'onto a mock after restart', () async {
      final secrets = MemorySecretStore();
      final service = PairingService(
        transport: MockLockTransport(),
        credentialStore: CredentialStore(secrets),
      );
      final lock = (await service.scanLocks()).first;
      final result = await service.pairLock(lock: lock);
      expect(result.credentials.simulated, isTrue);
      expect((await CredentialStore(secrets).load())!.simulated, isTrue);
      expect('${result.credentials}', contains('simulated'));

      final setup = await loadAppSetup(
        secrets: secrets,
        guestFile: MemoryGuestStorage(),
      );
      expect(setup.simulation, isFalse);
      expect(setup.deviceId, _setupDeviceId);
      expect(setup.transport, isA<MockLockTransport>());
      expect(await _inSetup(setup.transport), isFalse);
    });

    test(
      'a real pairing has no flag and still opens the BLE transport',
      () async {
        final secrets = MemorySecretStore();
        final store = CredentialStore(secrets);
        await store.savePairing(
          LockCredentials(deviceId: _setupDeviceId, masterSeed: _realSeed),
        );
        expect((await store.pairedLocks()).single.simulated, isFalse);
        expect((await store.load())!.simulated, isFalse);
        final setup = await loadAppSetup(
          secrets: secrets,
          guestFile: MemoryGuestStorage(),
        );
        expect(setup.transport, isA<FlutterBlueLockTransport>());
      },
    );

    test('re-saving a real pairing clears an old mock flag', () async {
      final secrets = MemorySecretStore();
      final store = CredentialStore(secrets);
      await store.savePairing(
        LockCredentials(deviceId: 1, masterSeed: _realSeed, simulated: true),
      );
      await store.savePairing(
        LockCredentials(deviceId: 2, masterSeed: _realSeed),
      );
      expect((await store.load())!.simulated, isFalse);
    });
  });

  group('PairingService.unpair', () {
    test('mock pairing: no CMD_UNPAIR, mock reset, everything wiped but '
        'the guest-book key', () async {
      final secrets = MemorySecretStore();
      final store = CredentialStore(secrets);
      final mock = MockLockTransport();
      final service = PairingService(transport: mock, credentialStore: store);
      final bookKey = await store.guestBookKey();
      await service.pairLock(lock: (await service.scanLocks()).first);

      final result = await service.unpair();
      expect(result.simulated, isTrue);
      expect(result.lockNotified, isFalse); // no CMD_UNPAIR was sent
      expect(await store.load(), isNull);
      expect(await store.pairedLocks(), isEmpty);
      expect(
        secrets.values.keys.where((k) => k.contains('master_seed')),
        isEmpty,
      );
      expect(await store.guestBookKey(), bookKey);
      expect(await _inSetup(mock), isTrue);
      expect(mock.isBonded(_setupLockId), isFalse);

      // The lock can be paired again.
      await service.pairLock(lock: (await service.scanLocks()).first);
      expect(await store.load(), isNotNull);
    });

    test('real pairing: sends CMD_UNPAIR "UNPR" under the HELLO nonce and '
        'accepts only its RESP_OK', () async {
      // A mock stands in for a real lock here: the stored pairing has no
      // mock flag, so the service must talk to it over the protocol.
      final mock = MockLockTransport()
        ..restorePairing(masterSeed: _realSeed, deviceId: _setupDeviceId);
      final spy = _UnpairSpy(mock);
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(
        LockCredentials(deviceId: _setupDeviceId, masterSeed: _realSeed),
      );

      final result = await PairingService(
        transport: spy,
        credentialStore: store,
      ).unpair();
      expect(result.simulated, isFalse);
      expect(result.lockNotified, isTrue);
      expect(spy.sent!.sublist(0, 4), [0x01, 0x30, 0x01, 0x10]);
      final opened = BleFrameCodec(BleKeys.derive(_realSeed, _setupDeviceId))
          .decryptBleFrame(rawFrame: spy.sent!, nonce: spy.hellos.single.nonce);
      expect(opened.plaintext, [0x52, 0x50, 0x4E, 0x55]); // "UNPR" LE
      expect(await store.load(), isNull);
      expect(await _inSetup(mock), isTrue);

      // The session nonce is single-use: replaying the frame fails.
      expect(await mock.unpair(spy.sent!), [
        0x01,
        0xFF,
        0x02,
        0x02,
        BleOpcode.cmdUnpair,
        BleErrorCode.nonceInvalid,
      ]);
    });

    test('lock rejects CMD_UNPAIR (wrong keys): phone still wiped, '
        'lockNotified false', () async {
      final mock = MockLockTransport()
        ..restorePairing(masterSeed: _realSeed, deviceId: _setupDeviceId);
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(
        LockCredentials(
          deviceId: _setupDeviceId,
          masterSeed: Uint8List(32), // not the lock's seed
        ),
      );
      final result = await PairingService(
        transport: mock,
        credentialStore: store,
      ).unpair();
      expect(result.lockNotified, isFalse);
      expect(await store.load(), isNull);
      expect(await _inSetup(mock), isFalse); // the lock kept its pairing
    });

    test('lock unreachable: phone still wiped, lockNotified false', () async {
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(
        LockCredentials(deviceId: _setupDeviceId, masterSeed: _realSeed),
      );
      final result = await PairingService(
        transport: const BleUnavailableTransport(),
        credentialStore: store,
      ).unpair();
      expect(result.simulated, isFalse);
      expect(result.lockNotified, isFalse);
      expect(await store.load(), isNull);
    });

    test('secure storage refusing the delete is reported', () async {
      final secrets = _NoDeleteSecretStore();
      final store = CredentialStore(secrets);
      await store.savePairing(
        LockCredentials(deviceId: _setupDeviceId, masterSeed: _realSeed),
      );
      await expectLater(
        PairingService(
          transport: MockLockTransport(),
          credentialStore: store,
        ).unpair(),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.storageFailed,
          ),
        ),
      );
      // Nothing was removed: the lock is still fully paired.
      expect((await store.load())!.deviceId, _setupDeviceId);
    });
  });

  group('Huỷ ghép đôi button', () {
    testWidgets('mock pairing: cancel keeps it; confirm returns to Mô phỏng '
        'at once and the lock can be paired again', (tester) async {
      _phone(tester);
      final mock = MockLockTransport();
      final secrets = MemorySecretStore();
      await tester.pumpWidget(_app(transport: mock, secrets: secrets));
      await tester.pumpAndSettle();
      await _openPairingTab(tester);
      expect(find.byKey(const ValueKey('paired-locks')), findsNothing);

      await _pairSetupLockInUi(tester);
      expect(find.text('Đã ghép đôi'), findsOneWidget);
      expect(find.byKey(const ValueKey('paired-28A1B2C3')), findsOneWidget);
      // Another lock can still be paired.
      expect(find.byKey(const ValueKey('scan-locks')), findsOneWidget);

      await _tapUnpair(tester, confirm: false);
      expect(find.text('Đã ghép đôi'), findsOneWidget);
      expect(await CredentialStore(secrets).load(), isNotNull);

      await _tapUnpair(tester, confirm: true);
      expect(find.text('Chế độ demo'), findsOneWidget);
      expect(find.text('Chưa ghép đôi khóa'), findsOneWidget);
      expect(find.byKey(const ValueKey('paired-locks')), findsNothing);
      // Mock pairing: no Bluetooth bond to forget.
      expect(find.byKey(const ValueKey('forget-device-hint')), findsNothing);
      expect(await CredentialStore(secrets).load(), isNull);
      expect(await _inSetup(mock), isTrue);

      // PINs come from the demo seed again (no restart).
      await tester.pumpAndSettle(const Duration(seconds: 5));
      await tester.tap(find.byIcon(Icons.dialpad_rounded));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('guest-name')), 'Khách');
      final gen = find.byIcon(Icons.password_rounded);
      await tester.ensureVisible(gen);
      await tester.pumpAndSettle();
      await tester.tap(gen);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
      await tester.pumpAndSettle();
      expect(find.text('956 481 967'), findsOneWidget);

      // And the same lock pairs again.
      await _openPairingTab(tester);
      await _pairSetupLockInUi(tester);
      expect(find.text('Đã ghép đôi'), findsOneWidget);
    });

    testWidgets('real lock unreachable: warns that the lock still holds the '
        'pairing, switches to the mock, and the log syncs again', (
      tester,
    ) async {
      _phone(tester);
      final secrets = MemorySecretStore();
      final paired = LockCredentials(
        deviceId: _setupDeviceId,
        masterSeed: _realSeed,
      );
      await CredentialStore(secrets).savePairing(paired);
      await tester.pumpWidget(
        _app(
          transport: const BleUnavailableTransport(),
          secrets: secrets,
          simulation: false,
          paired: paired,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.history_rounded));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('log-7')), findsNothing);

      await _openPairingTab(tester);
      await _tapUnpair(tester, confirm: true);
      expect(find.text('Chế độ demo'), findsOneWidget);
      expect(find.text('Chưa báo được cho khóa'), findsOneWidget);
      expect(find.textContaining('đặt lại khóa'), findsAtLeastNWidgets(1));
      expect(find.textContaining('CMD_UNPAIR'), findsNothing);
      // The phone could not drop its Bluetooth bond: forget it in settings.
      expect(find.byKey(const ValueKey('forget-device-hint')), findsOneWidget);
      expect(await CredentialStore(secrets).load(), isNull);

      await tester.tap(find.byIcon(Icons.history_rounded));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('log-7')), findsOneWidget);
    });
  });
}
