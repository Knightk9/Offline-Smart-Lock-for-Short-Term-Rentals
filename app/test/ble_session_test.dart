// TV4 feedback §2.1–2.2: one BLE link per exchange, closed when done;
// CMD_UNPAIR is verified before the seed is wiped and the OS bond removed.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/lock/lock_client.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/pairing/pairing_service.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

const _lockId = '24:6F:28:A1:B2:C3';
const _deviceId = 0x28A1B2C3;
final _seed = Uint8List.fromList(List.generate(32, (i) => 0x40 + i));

/// A mock lock behind a "radio link": records every call in order.
final class _Link implements LockTransport, LockLink {
  _Link(this.inner, {this.bondRemovable = true});
  final MockLockTransport inner;
  final bool bondRemovable;
  final calls = <String>[];

  /// Runs when [forgetBond] is called, to look at the store at that moment.
  Future<void> Function()? onForgetBond;

  @override
  Future<LockHello> hello() {
    calls.add('hello');
    return inner.hello();
  }

  @override
  Future<Uint8List> command(Uint8List frame) {
    calls.add('command');
    return inner.command(frame);
  }

  @override
  Future<List<DiscoveredLock>> scanLocks() => inner.scanLocks();
  @override
  Future<void> bond(String lockId) {
    calls.add('bond');
    return inner.bond(lockId);
  }

  @override
  Future<ProvisionSeed> provisionInit(String lockId) {
    calls.add('init');
    return inner.provisionInit(lockId);
  }

  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) {
    calls.add('confirm');
    return inner.provisionConfirm(lockId, frame);
  }

  @override
  Future<Uint8List> unpair(Uint8List frame) {
    calls.add('unpair');
    return inner.unpair(frame);
  }

  @override
  Future<void> endSession() async => calls.add('end');

  @override
  Future<bool> forgetBond() async {
    calls.add('forgetBond');
    await onForgetBond?.call();
    return bondRemovable;
  }

  @override
  void useLock(String? lockId) => calls.add('use $lockId');
}

void main() {
  final keys = MockLockTransport.demoKeys;

  test('a single command closes the link after its reply', () async {
    final link = _Link(MockLockTransport());
    await LockClient(link, keys).syncTime(DateTime.now());
    expect(link.calls, ['hello', 'command', 'end']);
  });

  test('a refused command still closes the link', () async {
    final link = _Link(MockLockTransport());
    await expectLater(
      LockClient(link, keys).sendForOk(BleOpcode.cmdSyncTime, [1, 2, 3]),
      throwsA(isA<LockCommandException>()),
    );
    expect(link.calls.last, 'end');
  });

  test('all log pages share one link, closed once at the end', () async {
    final link = _Link(MockLockTransport(eventCount: 20));
    final result = await syncLogs(link, keys);
    expect(result.records, hasLength(20));
    expect(link.calls.where((c) => c == 'command'), hasLength(4));
    expect(link.calls.where((c) => c == 'end'), hasLength(1));
    expect(link.calls.last, 'end');
  });

  test('pairing keeps one link from bond to confirm, then closes it', () async {
    final link = _Link(MockLockTransport());
    final service = PairingService(
      transport: link,
      credentialStore: CredentialStore(MemorySecretStore()),
    );
    final lock = (await service.scanLocks()).firstWhere((l) => l.inSetupMode);
    await service.pairLock(lock: lock);
    expect(link.calls, ['bond', 'init', 'confirm', 'end']);
  });

  group('unpair', () {
    Future<(CredentialStore, _Link)> paired({bool bondRemovable = true}) async {
      final mock = MockLockTransport()
        ..restorePairing(masterSeed: _seed, deviceId: _deviceId);
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(
        LockCredentials(deviceId: _deviceId, masterSeed: _seed),
      );
      return (store, _Link(mock, bondRemovable: bondRemovable));
    }

    test('verifies RESP_OK, wipes the seed, then removes the bond and hangs '
        'up', () async {
      final (store, link) = await paired();
      LockCredentials? atForget = LockCredentials(
        deviceId: 1,
        masterSeed: Uint8List(32),
      );
      link.onForgetBond = () async {
        atForget = await store.load();
      };
      final result = await PairingService(
        transport: link,
        credentialStore: store,
      ).unpair();
      expect(link.calls, ['hello', 'unpair', 'forgetBond', 'end']);
      expect(atForget, isNull); // seed already gone when the bond is removed
      expect(result.lockNotified, isTrue);
      expect(result.bondRemoved, isTrue);
      expect(await store.load(), isNull);
    });

    test('iOS: bond not removable from code is reported', () async {
      final (store, link) = await paired(bondRemovable: false);
      final result = await PairingService(
        transport: link,
        credentialStore: store,
      ).unpair();
      expect(result.lockNotified, isTrue);
      expect(result.bondRemoved, isFalse);
    });

    test('a refused CMD_UNPAIR does not touch the bond', () async {
      final mock = MockLockTransport()
        ..restorePairing(masterSeed: _seed, deviceId: _deviceId);
      final store = CredentialStore(MemorySecretStore());
      await store.savePairing(
        LockCredentials(deviceId: _deviceId, masterSeed: Uint8List(32)),
      );
      final link = _Link(mock);
      final result = await PairingService(
        transport: link,
        credentialStore: store,
      ).unpair();
      expect(link.calls, ['hello', 'unpair', 'end']);
      expect(result.lockNotified, isFalse);
      expect(result.bondRemoved, isFalse);
      expect(mock.isBonded(_lockId), isTrue);
    });
  });

  testWidgets('switching between real locks points the link at the chosen '
      'lock', (tester) async {
    final store = CredentialStore(MemorySecretStore());
    final a = LockCredentials(deviceId: 0x0A0A0A0A, masterSeed: _seed);
    final b = LockCredentials(deviceId: 0x0B0B0B0B, masterSeed: _seed);
    await store.savePairing(a, name: 'A', lockId: 'AA:AA');
    await store.savePairing(b, name: 'B', lockId: 'BB:BB');
    final link = _Link(MockLockTransport());
    await tester.pumpWidget(
      OwnerApp(
        transport: link,
        pinEngine: OfflinePinEngine(kPin: b.kPin),
        deviceId: b.deviceId,
        keys: BleKeys.derive(_seed, b.deviceId),
        guestBook: GuestBook(kPin: b.kPin, storage: MemoryGuestStorage()),
        credentialStore: store,
        simulation: false,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.bluetooth_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('paired-0A0A0A0A')));
    await tester.pumpAndSettle();
    // Nhật ký syncs the new lock right away: after the switch, not before.
    final use = link.calls.indexOf('use AA:AA');
    expect(use, greaterThanOrEqualTo(0));
    expect(link.calls.lastIndexOf('hello'), greaterThan(use));
    expect(await store.activeDeviceId(), a.deviceId);
    await tester.tap(find.byKey(const ValueKey('paired-0B0B0B0B')));
    await tester.pumpAndSettle();
    expect(link.calls.where((c) => c.startsWith('use')), [
      'use AA:AA',
      'use BB:BB',
    ]);
  });
}
