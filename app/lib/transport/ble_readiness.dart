import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'lock_transport.dart';

/// Answer to a runtime permission request.
enum BlePermission {
  granted,
  denied,

  /// Denied for good: Android shows no dialog again, only Settings can
  /// grant it.
  blocked,
}

/// What the phone says before a scan. [AndroidBleHost] asks Android;
/// tests use a fake.
abstract interface class BleHost {
  /// Android API level; 0 when not on Android (nothing is checked then).
  Future<int> androidSdk();

  /// True when Bluetooth is on, false when off, null with no BLE adapter.
  Future<bool?> isBluetoothOn();

  /// Asks for what a scan needs: Nearby devices (`BLUETOOTH_SCAN` +
  /// `BLUETOOTH_CONNECT`) on Android 12+, location on Android 11 and older.
  Future<BlePermission> requestScanPermissions();

  /// Location services on (needed to scan on Android 11 and older).
  Future<bool> isLocationEnabled();

  Future<void> openSettings(BleSettingsPage page);
}

/// [BleHost] over the `smart_lock_owner/ble_ready` channel of
/// `MainActivity.kt`.
final class AndroidBleHost implements BleHost {
  const AndroidBleHost();

  static const _channel = MethodChannel('smart_lock_owner/ble_ready');

  @override
  Future<int> androidSdk() async {
    if (!Platform.isAndroid) return 0;
    return await _channel.invokeMethod<int>('sdkInt') ?? 0;
  }

  @override
  Future<bool?> isBluetoothOn() async =>
      switch (await _channel.invokeMethod<String>('bluetoothState')) {
        'on' => true,
        'unsupported' => null,
        _ => false,
      };

  @override
  Future<BlePermission> requestScanPermissions() async =>
      switch (await _channel.invokeMethod<String>('requestScanPermissions')) {
        'granted' => BlePermission.granted,
        'blocked' => BlePermission.blocked,
        _ => BlePermission.denied,
      };

  @override
  Future<bool> isLocationEnabled() async =>
      await _channel.invokeMethod<bool>('isLocationEnabled') ?? false;

  @override
  Future<void> openSettings(BleSettingsPage page) =>
      _channel.invokeMethod<void>('openSettings', page.name);
}

/// Why the phone cannot scan yet, with the one sentence the owner sees and
/// the settings page that fixes it (null: try again, Android asks again).
enum BleBlocker {
  unsupported('Điện thoại này không có Bluetooth nên không tìm được khoá.'),
  bluetoothOff(
    'Bluetooth đang tắt, hãy bật Bluetooth.',
    BleSettingsPage.bluetooth,
  ),
  nearbyDenied('Cần cấp quyền Thiết bị lân cận để tìm khoá.'),
  nearbyBlocked(
    'Quyền Thiết bị lân cận đang bị chặn, hãy bật lại trong Cài đặt.',
    BleSettingsPage.app,
  ),
  locationPermissionDenied('Cần cấp quyền Vị trí để tìm khoá.'),
  locationPermissionBlocked(
    'Quyền Vị trí đang bị chặn, hãy bật lại trong Cài đặt.',
    BleSettingsPage.app,
  ),
  locationOff(
    'Vị trí đang tắt, hãy bật Vị trí để tìm khoá.',
    BleSettingsPage.location,
  );

  const BleBlocker(this.message, [this.settings]);

  final String message;
  final BleSettingsPage? settings;

  ProvisioningException get exception => ProvisioningException(
    ProvisioningFailure.bluetoothNotReady,
    message,
    settings: settings,
  );
}

/// The phone can scan; how to call `startScan`.
final class BleScanReady {
  const BleScanReady({required this.checkLocationServices});

  /// flutter_blue_plus's own location check: only Android 11 and older
  /// need location to scan. Android 12+ declares `BLUETOOTH_SCAN` with
  /// `neverForLocation`.
  final bool checkLocationServices;
}

/// Checks, in this order, that the phone can scan: Bluetooth on, scan
/// permission, then location on (Android 11 and older only). Throws the
/// first [BleBlocker] as a [ProvisioningException].
final class BleReadiness {
  const BleReadiness([this.host = const AndroidBleHost()]);

  final BleHost host;

  /// API level of Android 12, from which scanning needs Nearby devices.
  static const android12 = 31;

  Future<BleScanReady> ensureScanReady() async {
    final sdk = await host.androidSdk();
    if (sdk == 0) return const BleScanReady(checkLocationServices: true);
    final modern = sdk >= android12;

    switch (await host.isBluetoothOn()) {
      case null:
        throw BleBlocker.unsupported.exception;
      case false:
        throw BleBlocker.bluetoothOff.exception;
      case true:
    }

    switch (await host.requestScanPermissions()) {
      case BlePermission.granted:
        break;
      case BlePermission.denied:
        throw (modern
                ? BleBlocker.nearbyDenied
                : BleBlocker.locationPermissionDenied)
            .exception;
      case BlePermission.blocked:
        throw (modern
                ? BleBlocker.nearbyBlocked
                : BleBlocker.locationPermissionBlocked)
            .exception;
    }

    if (!modern && !await host.isLocationEnabled()) {
      throw BleBlocker.locationOff.exception;
    }
    return BleScanReady(checkLocationServices: !modern);
  }

  Future<void> openSettings(BleSettingsPage page) => host.openSettings(page);
}
