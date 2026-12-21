import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'ble_config.dart';

/// One advertisement seen while scanning, without platform types.
final class BleAdvert {
  const BleAdvert({
    required this.id,
    required this.name,
    required this.serviceUuids,
    required this.manufacturerData,
    required this.rssi,
  });

  /// BLE remote id (MAC on Android, UUID on iOS).
  final String id;

  /// Complete Local Name from the scan response (e.g. `SLOCK-C3D4`).
  final String name;

  /// Advertised 128-bit service UUIDs, lower case with dashes.
  final List<String> serviceUuids;

  /// Manufacturer Data by company id.
  final Map<int, List<int>> manufacturerData;
  final int rssi;
}

/// The lock's Tunnel GATT service has no `RX_CMD` / `TX_RESP` (or is
/// missing): this device is not a SmartLock.
final class BleServiceMissingException implements Exception {
  const BleServiceMissingException(this.uuid);
  final String uuid;

  @override
  String toString() => 'BleServiceMissingException: $uuid';
}

/// The radio calls [FlutterBlueLockTransport] makes, one link at a time,
/// so the order of the connection steps can be checked with a fake radio.
/// Each call returns once its step has finished on the platform.
abstract interface class BleRadio {
  /// Scans for [serviceUuid] for [timeout]; every result goes to [onAdvert].
  /// [checkLocationServices]: fail when location is off (Android 11 and
  /// older need it to scan).
  Future<void> scan({
    required String serviceUuid,
    required Duration timeout,
    required bool checkLocationServices,
    required void Function(BleAdvert advert) onAdvert,
  });

  /// Opens the GATT link to [deviceId]. Asks for no MTU and no connection
  /// parameters: those wait until the link is encrypted.
  Future<void> connect(String deviceId, {required Duration timeout});

  /// Bonds (LE Secure Connections, OLED passkey) and returns once the link
  /// is encrypted. Android: `createBond`, immediate when already bonded.
  /// iOS has no bonding API: it bonds when [enableNotify] first touches the
  /// `ENC_MITM` `TX_RESP` descriptor, so this returns at once there.
  Future<void> bond({required Duration timeout});

  /// Finds the Tunnel service and its `RX_CMD` / `TX_RESP`. Throws
  /// [BleServiceMissingException] if any of them is missing.
  Future<void> discoverServices({required Duration timeout});

  /// Subscribes [onPacket] to `TX_RESP` and enables its notifications.
  Future<void> enableNotify(
    void Function(List<int> packet) onPacket, {
    required Duration timeout,
  });

  /// Asks for [mtu]; returns the MTU now in use. iOS negotiates the MTU
  /// itself, so there this only reads it.
  Future<int> requestMtu(int mtu, {required Duration timeout});

  /// Writes one packet to `RX_CMD`.
  Future<void> write(List<int> packet);

  /// ATT MTU of the current link (23 when not connected).
  int get mtu;

  /// The link opened by [connect] is still up.
  bool get isConnected;

  /// Closes the link; never throws.
  Future<void> disconnect();

  /// Removes the OS bond with [deviceId]. False where the platform cannot
  /// (iOS) or it failed.
  Future<bool> removeBond(String deviceId);
}

/// [BleRadio] on `flutter_blue_plus`.
final class FlutterBlueRadio implements BleRadio {
  FlutterBlueRadio();

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  BluetoothCharacteristic? _tx;
  StreamSubscription<List<int>>? _notifySub;

  static int _seconds(Duration d) => d.inSeconds < 1 ? 1 : d.inSeconds;

  BluetoothDevice get _linked =>
      _device ?? (throw StateError('BLE link not connected'));

  @override
  Future<void> scan({
    required String serviceUuid,
    required Duration timeout,
    required bool checkLocationServices,
    required void Function(BleAdvert advert) onAdvert,
  }) async {
    final sub = FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        final ad = r.advertisementData;
        onAdvert(
          BleAdvert(
            id: r.device.remoteId.str,
            name: ad.advName.isNotEmpty ? ad.advName : r.device.platformName,
            serviceUuids: [
              for (final g in ad.serviceUuids) g.str128.toLowerCase(),
            ],
            manufacturerData: ad.manufacturerData,
            rssi: r.rssi,
          ),
        );
      }
    });
    try {
      await FlutterBluePlus.startScan(
        withServices: [Guid(serviceUuid)],
        timeout: timeout,
        androidCheckLocationServices: checkLocationServices,
      );
      await FlutterBluePlus.isScanning.where((s) => !s).first;
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<void> connect(String deviceId, {required Duration timeout}) async {
    final device = BluetoothDevice.fromId(deviceId);
    _device = device;
    await device.connect(
      license: BleConfig.fbpLicense,
      timeout: timeout,
      // flutter_blue_plus asks for MTU 512 right after connecting unless
      // told not to; the lock gets its MTU request only once encrypted.
      mtu: null,
    );
  }

  @override
  Future<void> bond({required Duration timeout}) async {
    if (!Platform.isAndroid) return;
    await _linked.createBond(timeout: _seconds(timeout));
  }

  @override
  Future<void> discoverServices({required Duration timeout}) async {
    final services = await _linked.discoverServices(timeout: _seconds(timeout));
    final service = services
        .where((s) => s.uuid == Guid(BleConfig.serviceUuid))
        .firstOrNull;
    if (service == null) {
      throw const BleServiceMissingException(BleConfig.serviceUuid);
    }
    BluetoothCharacteristic char(String uuid) =>
        service.characteristics
            .where((c) => c.uuid == Guid(uuid))
            .firstOrNull ??
        (throw BleServiceMissingException(uuid));
    _rx = char(BleConfig.rxCmdUuid);
    _tx = char(BleConfig.txRespUuid);
  }

  @override
  Future<void> enableNotify(
    void Function(List<int> packet) onPacket, {
    required Duration timeout,
  }) async {
    final tx = _tx ?? (throw StateError('TX_RESP not discovered'));
    await _notifySub?.cancel();
    final sub = _notifySub = tx.onValueReceived.listen(onPacket);
    _linked.cancelWhenDisconnected(sub);
    await tx.setNotifyValue(true, timeout: _seconds(timeout));
  }

  @override
  Future<int> requestMtu(int mtu, {required Duration timeout}) async {
    final device = _linked;
    if (!Platform.isAndroid) return device.mtuNow;
    return device.requestMtu(mtu, timeout: _seconds(timeout));
  }

  @override
  Future<void> write(List<int> packet) async {
    final rx = _rx ?? (throw StateError('RX_CMD not discovered'));
    await rx.write(packet);
  }

  @override
  int get mtu => _device?.mtuNow ?? 23;

  @override
  bool get isConnected => _device?.isConnected ?? false;

  @override
  Future<void> disconnect() async {
    await _notifySub?.cancel();
    _notifySub = null;
    _rx = null;
    _tx = null;
    final device = _device;
    _device = null;
    if (device == null) return;
    try {
      await device.disconnect();
    } on Object {
      // Already gone.
    }
  }

  @override
  Future<bool> removeBond(String deviceId) async {
    if (!Platform.isAndroid) return false;
    try {
      await BluetoothDevice.fromId(deviceId).removeBond();
      return true;
    } on Object {
      return false;
    }
  }
}
