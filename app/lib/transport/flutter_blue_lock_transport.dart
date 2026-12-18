import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../crypto/ble_frame.dart';
import 'ble_chunking.dart';
import 'ble_config.dart';
import 'lock_transport.dart';

/// The BLE link failed or the lock answered something unexpected.
final class BleTransportException implements Exception {
  const BleTransportException(this.message, {this.errorCode});
  final String message;

  /// `RESP_ERR` code when the lock refused a Mode A request.
  final int? errorCode;

  @override
  String toString() => 'BleTransportException: $message';
}

/// [LockTransport] over the lock's Tunnel GATT service (SPEC §3.1) with
/// `flutter_blue_plus`: scan, connect, ask for MTU 247, write frames to
/// `RX_CMD` and read replies from `TX_RESP` notifications, chunking both
/// ways below MTU 185. Frames are passed through as they are; building and
/// verifying them stays in `LockClient` / `PairingService`.
///
/// Not yet tried against the board.
final class FlutterBlueLockTransport implements LockTransport, LockLink {
  FlutterBlueLockTransport({String? lockId})
    : _lockId = lockId; // ignore: prefer_initializing_formals

  /// Remote id of the paired lock (MAC on Android, UUID on iOS). Null:
  /// found by scanning for a lock in `PROVISIONED_NORMAL`.
  String? get lockId => _lockId;
  String? _lockId;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  StreamSubscription<List<int>>? _notifySub;
  final _reassembler = BleFrameReassembler();
  Completer<Uint8List>? _pending;
  Future<void> _queue = Future.value();

  // ---- LockTransport ----

  @override
  Future<List<DiscoveredLock>> scanLocks() async {
    final found = <String, DiscoveredLock>{};
    final sub = FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        final lock = _toLock(r);
        if (lock != null) found[lock.id] = lock;
      }
    });
    try {
      await FlutterBluePlus.startScan(
        withServices: [Guid(BleConfig.serviceUuid)],
        timeout: BleConfig.scanTimeout,
      );
      await FlutterBluePlus.isScanning.where((s) => !s).first;
    } finally {
      await sub.cancel();
    }
    return found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
  }

  @override
  Future<void> bond(String lockId) async {
    try {
      await _connect(lockId);
      // Android asks for the OLED passkey in the system dialog; iOS bonds
      // on the first access to an ENC_MITM characteristic (setNotifyValue).
      if (Platform.isAndroid) {
        await _device!.createBond(timeout: BleConfig.bondTimeout.inSeconds);
      }
    } on ProvisioningException {
      rethrow;
    } on Object catch (e) {
      await _disconnect();
      throw ProvisioningException(
        ProvisioningFailure.bondingFailed,
        'Ghép đôi Bluetooth không thành công (${e.runtimeType}).',
      );
    }
  }

  @override
  Future<ProvisionSeed> provisionInit(String lockId) async {
    await _connect(lockId);
    final reply = await _exchange(_modeA(BleOpcode.cmdProvisionInit));
    final err = BleRespErr.tryParse(reply);
    if (err != null) {
      throw ProvisioningException(
        err.code == BleErrorCode.invalidState
            ? ProvisioningFailure.invalidState
            : ProvisioningFailure.protocolError,
        'Khóa từ chối thiết lập.',
        protocolErrorCode: err.code,
      );
    }
    try {
      return ProvisionSeed.fromPayload(
        _modeAPayload(reply, BleOpcode.respProvisionSeed),
      );
    } on FormatException {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Khóa trả lời sai định dạng.',
      );
    }
  }

  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) async {
    await _connect(lockId);
    final reply = await _exchange(frame);
    _lockId = lockId; // From now on this is the paired lock.
    return reply;
  }

  @override
  Future<LockHello> hello() async {
    await _connect(await _pairedLockId());
    final reply = await _exchange(_modeA(BleOpcode.cmdHello));
    final err = BleRespErr.tryParse(reply);
    if (err != null) {
      throw BleTransportException('HELLO refused', errorCode: err.code);
    }
    return LockHello.fromPayload(_modeAPayload(reply, BleOpcode.respNonce));
  }

  @override
  Future<Uint8List> command(Uint8List frame) => _exchange(frame);

  /// Only the exchange: the caller verifies `RESP_OK` before the seed is
  /// wiped and [forgetBond] is called (TV4 feedback §2.2).
  @override
  Future<Uint8List> unpair(Uint8List frame) => _exchange(frame);

  /// Android can remove the bond from code; iOS cannot.
  @override
  Future<bool> forgetBond() async {
    final id = _lockId;
    final device = _device ?? (id == null ? null : BluetoothDevice.fromId(id));
    _lockId = null;
    if (!Platform.isAndroid || device == null) return false;
    try {
      await device.removeBond();
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> endSession() => _disconnect();

  @override
  void useLock(String? lockId) {
    if (lockId == _lockId) return;
    _lockId = lockId;
    _disconnect(); // The next exchange connects to the new lock.
  }

  /// Closes the link (e.g. when the app goes to the background).
  Future<void> close() => _disconnect();

  // ---- Link ----

  Future<String> _pairedLockId() async {
    final known = _lockId;
    if (known != null) return known;
    final locks = await scanLocks();
    for (final lock in locks) {
      if (!lock.inSetupMode) return _lockId = lock.id;
    }
    throw const BleTransportException('Không thấy khóa đã ghép đôi ở gần');
  }

  Future<void> _connect(String lockId) async {
    final current = _device;
    if (current != null &&
        current.remoteId.str == lockId &&
        current.isConnected &&
        _rx != null) {
      return;
    }
    await _disconnect();
    final device = BluetoothDevice.fromId(lockId);
    try {
      await device.connect(
        license: BleConfig.fbpLicense,
        timeout: BleConfig.connectTimeout,
        mtu: Platform.isAndroid ? BleConfig.requestedMtu : null,
      );
      final service = (await device.discoverServices()).firstWhere(
        (s) => s.uuid == Guid(BleConfig.serviceUuid),
      );
      BluetoothCharacteristic char(String uuid) =>
          service.characteristics.firstWhere((c) => c.uuid == Guid(uuid));
      final rx = char(BleConfig.rxCmdUuid);
      final tx = char(BleConfig.txRespUuid);
      _device = device;
      _notifySub = tx.onValueReceived.listen(_onNotify);
      device.cancelWhenDisconnected(_notifySub!);
      await tx.setNotifyValue(true);
      _rx = rx;
    } on StateError {
      await device.disconnect();
      throw ProvisioningException(
        ProvisioningFailure.lockNotFound,
        'Thiết bị không có dịch vụ khóa (${BleConfig.serviceUuid}).',
      );
    } on Object {
      await _disconnect();
      rethrow;
    }
  }

  Future<void> _disconnect() async {
    await _notifySub?.cancel();
    _notifySub = null;
    _rx = null;
    _reassembler.reset();
    final device = _device;
    _device = null;
    if (device != null && device.isConnected) await device.disconnect();
  }

  int get _mtu => _device?.mtuNow ?? 23;

  void _onNotify(List<int> packet) {
    final pending = _pending;
    if (pending == null || pending.isCompleted) return;
    try {
      final frame = _reassembler.add(packet, mtu: _mtu);
      if (frame != null) pending.complete(frame);
    } on FormatException catch (e) {
      pending.completeError(BleTransportException(e.message));
    }
  }

  /// Writes [frame] (chunked if needed) and waits for one whole reply.
  /// One exchange at a time: the lock keeps a single HELLO nonce.
  Future<Uint8List> _exchange(Uint8List frame) {
    final run = _queue.then((_) => _exchangeNow(frame));
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<Uint8List> _exchangeNow(Uint8List frame) async {
    final rx = _rx;
    if (rx == null) throw const BleTransportException('Chưa kết nối khóa');
    _reassembler.reset();
    final pending = _pending = Completer<Uint8List>();
    try {
      for (final packet in BleChunking.split(frame, _mtu)) {
        await rx.write(packet);
      }
      return await pending.future.timeout(BleConfig.replyTimeout);
    } on TimeoutException {
      _reassembler.reset();
      throw const BleTransportException('Khóa không trả lời');
    } finally {
      _pending = null;
    }
  }

  // ---- Frames ----

  /// Mode A request with an empty payload (`CMD_HELLO`,
  /// `CMD_PROVISION_INIT`).
  static Uint8List _modeA(int opcode) =>
      Uint8List.fromList([BleFrameCodec.version, opcode, 0, 0]);

  /// Payload of a Mode A response with [opcode].
  static Uint8List _modeAPayload(Uint8List frame, int opcode) {
    if (frame.length < 4 ||
        frame[0] != BleFrameCodec.version ||
        frame[1] != opcode ||
        frame[2] & BleFrameFlag.encrypted != 0 ||
        frame.length != 4 + frame[3]) {
      throw const FormatException('Unexpected reply frame');
    }
    return Uint8List.sublistView(frame, 4);
  }

  /// A scan result with our service; the state flag is the first byte of
  /// Manufacturer Data `0xFFFF`.
  static DiscoveredLock? _toLock(ScanResult r) {
    final ad = r.advertisementData;
    final name = ad.advName.isNotEmpty ? ad.advName : r.device.platformName;
    if (BleConfig.deviceNamePrefix.isNotEmpty &&
        !name.startsWith(BleConfig.deviceNamePrefix)) {
      return null;
    }
    final msd = ad.manufacturerData[BleConfig.manufacturerId];
    final state = msd != null && msd.isNotEmpty && msd[0] == 0x01
        ? LockAdvertisingState.provisionedNormal
        : LockAdvertisingState.unprovisionedSetup;
    return DiscoveredLock(
      id: r.device.remoteId.str,
      name: name,
      state: state,
      rssi: r.rssi,
    );
  }
}
