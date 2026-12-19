import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/screens/pairing_screen.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/ble_config.dart';
import 'package:smart_lock_owner/transport/ble_radio.dart';
import 'package:smart_lock_owner/transport/ble_readiness.dart';
import 'package:smart_lock_owner/transport/flutter_blue_lock_transport.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';

/// Fake phone that records what was asked, in order.
final class _FakeHost implements BleHost {
  _FakeHost({
    this.sdk = 34,
    this.bluetooth = true,
    this.permission = BlePermission.granted,
    this.location = true,
  });

  final int sdk;
  final bool? bluetooth;
  final BlePermission permission;
  final bool location;
  final calls = <String>[];
  final opened = <BleSettingsPage>[];

  @override
  Future<int> androidSdk() async {
    calls.add('sdk');
    return sdk;
  }

  @override
  Future<bool?> isBluetoothOn() async {
    calls.add('bluetooth');
    return bluetooth;
  }

  @override
  Future<BlePermission> requestScanPermissions() async {
    calls.add('permission');
    return permission;
  }

  @override
  Future<bool> isLocationEnabled() async {
    calls.add('location');
    return location;
  }

  @override
  Future<void> openSettings(BleSettingsPage page) async => opened.add(page);
}

Future<ProvisioningException> _blocked(_FakeHost host) async {
  try {
    await BleReadiness(host).ensureScanReady();
  } on ProvisioningException catch (e) {
    return e;
  }
  fail('scan was not blocked');
}

/// Radio that only records scans and the location flag they used.
final class _ScanRadio implements BleRadio {
  final scans = <bool>[];

  @override
  Future<void> scan({
    required String serviceUuid,
    required Duration timeout,
    required bool checkLocationServices,
    required void Function(BleAdvert advert) onAdvert,
  }) async {
    scans.add(checkLocationServices);
    onAdvert(
      BleAdvert(
        id: 'AA',
        name: 'SLOCK-C3D4',
        serviceUuids: [BleConfig.serviceUuid.toLowerCase()],
        manufacturerData: const {},
        rssi: -50,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Transport whose scan fails with [error].
final class _BlockedTransport implements LockTransport {
  _BlockedTransport(this.error);
  final ProvisioningException error;

  @override
  Future<List<DiscoveredLock>> scanLocks() async => throw error;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  group('checks in order: Bluetooth, permission, location', () {
    test('Bluetooth off stops before any permission dialog', () async {
      final host = _FakeHost(bluetooth: false);
      final e = await _blocked(host);
      expect(e.failure, ProvisioningFailure.bluetoothNotReady);
      expect(e.message, 'Bluetooth đang tắt, hãy bật Bluetooth.');
      expect(e.settings, BleSettingsPage.bluetooth);
      expect(host.calls, ['sdk', 'bluetooth']);
    });

    test('no Bluetooth adapter', () async {
      final e = await _blocked(_FakeHost(bluetooth: null));
      expect(e.message, BleBlocker.unsupported.message);
      expect(e.settings, isNull);
    });

    test('Android 12+: Nearby devices denied, asked again next scan', () async {
      final host = _FakeHost(permission: BlePermission.denied);
      final e = await _blocked(host);
      expect(e.message, 'Cần cấp quyền Thiết bị lân cận để tìm khoá.');
      expect(e.settings, isNull);
      expect(host.calls, ['sdk', 'bluetooth', 'permission']);
    });

    test('Android 12+: denied for good offers Settings', () async {
      final e = await _blocked(_FakeHost(permission: BlePermission.blocked));
      expect(e.message, BleBlocker.nearbyBlocked.message);
      expect(e.settings, BleSettingsPage.app);
    });

    test('Android 12+: location is not checked, plugin check off', () async {
      final host = _FakeHost(sdk: 31, location: false);
      final ready = await BleReadiness(host).ensureScanReady();
      expect(ready.checkLocationServices, isFalse);
      expect(host.calls, ['sdk', 'bluetooth', 'permission']);
    });

    test('Android 11: location permission, then location on', () async {
      expect(
        (await _blocked(_FakeHost(sdk: 30, permission: BlePermission.denied)))
            .message,
        'Cần cấp quyền Vị trí để tìm khoá.',
      );
      expect(
        (await _blocked(_FakeHost(sdk: 30, permission: BlePermission.blocked)))
            .settings,
        BleSettingsPage.app,
      );

      final off = _FakeHost(sdk: 30, location: false);
      final e = await _blocked(off);
      expect(e.message, 'Vị trí đang tắt, hãy bật Vị trí để tìm khoá.');
      expect(e.settings, BleSettingsPage.location);
      expect(off.calls, ['sdk', 'bluetooth', 'permission', 'location']);

      final ready = await BleReadiness(_FakeHost(sdk: 30)).ensureScanReady();
      expect(ready.checkLocationServices, isTrue);
    });

    test(
      'Bluetooth off is reported first even with everything else missing',
      () async {
        final host = _FakeHost(
          sdk: 29,
          bluetooth: false,
          permission: BlePermission.blocked,
          location: false,
        );
        expect((await _blocked(host)).settings, BleSettingsPage.bluetooth);
      },
    );
  });

  group('transport scan', () {
    test('blocked: no scan is started', () async {
      final radio = _ScanRadio();
      final transport = FlutterBlueLockTransport(
        radio: radio,
        readiness: BleReadiness(_FakeHost(bluetooth: false)),
      );
      await expectLater(
        transport.scanLocks(),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.bluetoothNotReady,
          ),
        ),
      );
      expect(radio.scans, isEmpty);
    });

    test('Android 12+ scans without the location check', () async {
      final radio = _ScanRadio();
      final locks = await FlutterBlueLockTransport(
        radio: radio,
        readiness: BleReadiness(_FakeHost(sdk: 33)),
      ).scanLocks();
      expect(radio.scans, [false]);
      expect(locks.single.name, 'SLOCK-C3D4');
    });

    test('Android 11 keeps the location check', () async {
      final radio = _ScanRadio();
      await FlutterBlueLockTransport(
        radio: radio,
        readiness: BleReadiness(_FakeHost(sdk: 30)),
      ).scanLocks();
      expect(radio.scans, [true]);
    });
  });

  group('Khóa tab shows one sentence and the settings button', () {
    Future<List<BleSettingsPage>> scanWith(
      WidgetTester tester,
      BleBlocker blocker,
    ) async {
      final opened = <BleSettingsPage>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PairingScreen(
              transport: _BlockedTransport(blocker.exception),
              credentialStore: CredentialStore(MemorySecretStore()),
              openSettings: (page) async => opened.add(page),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('scan-locks')));
      await tester.pumpAndSettle();
      expect(find.text('Không tìm được khóa'), findsOneWidget);
      expect(find.text(blocker.message), findsWidgets);
      return opened;
    }

    testWidgets('Bluetooth off opens Bluetooth settings', (tester) async {
      final opened = await scanWith(tester, BleBlocker.bluetoothOff);
      await tester.tap(find.text('Mở cài đặt Bluetooth'));
      await tester.pumpAndSettle();
      expect(opened, [BleSettingsPage.bluetooth]);
    });

    testWidgets('permission denied for good opens the app settings', (
      tester,
    ) async {
      final opened = await scanWith(tester, BleBlocker.nearbyBlocked);
      await tester.tap(find.byKey(const ValueKey('pairing-error-settings')));
      await tester.pumpAndSettle();
      expect(opened, [BleSettingsPage.app]);
      expect(find.text('Mở Cài đặt'), findsOneWidget);
    });

    testWidgets('permission denied once: no settings button, scan again', (
      tester,
    ) async {
      await scanWith(tester, BleBlocker.nearbyDenied);
      expect(
        find.byKey(const ValueKey('pairing-error-settings')),
        findsNothing,
      );
    });

    testWidgets('location off opens location settings', (tester) async {
      final opened = await scanWith(tester, BleBlocker.locationOff);
      await tester.tap(find.text('Mở cài đặt Vị trí'));
      await tester.pumpAndSettle();
      expect(opened, [BleSettingsPage.location]);
    });
  });

  test('every blocker has a sentence ending in a full stop', () {
    for (final b in BleBlocker.values) {
      expect(b.message, endsWith('.'), reason: b.name);
      expect(b.exception.failure, ProvisioningFailure.bluetoothNotReady);
    }
  });
}
