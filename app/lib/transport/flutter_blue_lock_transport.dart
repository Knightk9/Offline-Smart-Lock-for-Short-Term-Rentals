import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../crypto/ble_frame.dart';
import 'ble_chunking.dart';
import 'ble_config.dart';
import 'ble_radio.dart';
import 'ble_readiness.dart';
import 'lock_transport.dart';

/// The steps of opening a link to the lock, in the order they run. A
/// command is written only after all of them have finished.
enum BleLinkStep {
  connect('Kết nối khóa'),
  bond('Ghép đôi và mã hoá liên kết'),
  discover('Tìm dịch vụ khóa'),
  notify('Bật thông báo TX_RESP'),
  mtu('Đặt MTU ${BleConfig.requestedMtu}');

  const BleLinkStep(this.label);

  /// Shown to the owner when this step fails.
  final String label;
}

/// How long each [BleLinkStep] may take.
final class BleStepTimeouts {
  const BleStepTimeouts({
    this.connect = BleConfig.connectTimeout,
    this.bond = BleConfig.bondTimeout,
    this.discover = const Duration(seconds: 10),
    // iOS shows the passkey dialog here, on the first ENC_MITM access.
    this.notify = BleConfig.bondTimeout,
    this.mtu = const Duration(seconds: 5),
  });

  final Duration connect;
  final Duration bond;
  final Duration discover;
  final Duration notify;
  final Duration mtu;

  Duration of(BleLinkStep step) => switch (step) {
    BleLinkStep.connect => connect,
    BleLinkStep.bond => bond,
    BleLinkStep.discover => discover,
    BleLinkStep.notify => notify,
    BleLinkStep.mtu => mtu,
  };
}

/// The BLE link failed or the lock answered something unexpected.
final class BleTransportException implements Exception {
  const BleTransportException(
    this.message, {
    this.errorCode,
    this.step,
    this.serviceMissing = false,
  });
  final String message;

  /// `RESP_ERR` code when the lock refused a Mode A request.
  final int? errorCode;

  /// The connection step that failed, if it was one.
  final BleLinkStep? step;

  /// The device has no Tunnel service: not a SmartLock.
  final bool serviceMissing;

  @override
  String toString() => 'BleTransportException: $message';
}

/// [LockTransport] over the lock's Tunnel GATT service (SPEC §3.1): scan
/// for `SLOCK-XXXX` advertising the service UUID, then open the link one
/// step at a time, each waited for with its own timeout:
///
/// connect (no MTU) → bond, link encrypted → settle 500 ms →
/// discoverServices → notify on `TX_RESP` → MTU 247 → commands.
///
/// No MTU or connection parameter request reaches the lock before the link
/// is encrypted. Frames are written to `RX_CMD` and read from `TX_RESP`
/// notifications, chunked both ways below MTU 185; building and verifying
/// them stays in `LockClient` / `PairingService`.
final class FlutterBlueLockTransport implements LockTransport, LockLink {
  FlutterBlueLockTransport({
    String? lockId,
    BleRadio? radio,
    this.readiness = const BleReadiness(),
    this.timeouts = const BleStepTimeouts(),
    this.postEncryptionSettle = BleConfig.postEncryptionSettleDelay,
  }) : _lockId = lockId, // ignore: prefer_initializing_formals
       _radio = radio ?? FlutterBlueRadio();

  final BleRadio _radio;

  /// Bluetooth on, permission and location, checked before every scan.
  final BleReadiness readiness;
  final BleStepTimeouts timeouts;

  /// Wait between bond (link encrypted) and discoverServices; see
  /// [BleConfig.postEncryptionSettleDelay].
  final Duration postEncryptionSettle;

  /// Remote id of the paired lock (MAC on Android, UUID on iOS). Null:
  /// found by scanning for a lock in `PROVISIONED_NORMAL`.
  String? get lockId => _lockId;
  String? _lockId;

  /// Lock the link is open to, once every [BleLinkStep] has finished.
  String? _linkedId;
  final _reassembler = BleFrameReassembler();
  Completer<Uint8List>? _pending;
  Future<void> _queue = Future.value();

  // ---- LockTransport ----

  /// Throws a [ProvisioningException] (`bluetoothNotReady`) naming what to
  /// fix when Bluetooth is off, a permission is missing or location is off.
  @override
  Future<List<DiscoveredLock>> scanLocks() async {
    final ready = await readiness.ensureScanReady();
    final found = <String, DiscoveredLock>{};
    await _radio.scan(
      serviceUuid: BleConfig.serviceUuid,
      timeout: BleConfig.scanTimeout,
      checkLocationServices: ready.checkLocationServices,
      onAdvert: (advert) {
        final lock = lockFromAdvert(advert);
        if (lock != null) found[lock.id] = lock;
      },
    );
    return found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
  }

  /// Connects, bonds (OLED passkey) and readies the link for pairing.
  @override
  Future<void> bond(String lockId) => _pairingLink(lockId);

  @override
  Future<ProvisionSeed> provisionInit(String lockId) async {
    await _pairingLink(lockId);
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
    await _pairingLink(lockId);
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
    final id = _lockId ?? _linkedId;
    _lockId = null;
    if (id == null) return false;
    return _radio.removeBond(id);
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

  /// [_connect] for pairing: a failed step becomes a [ProvisioningException]
  /// that names it.
  Future<void> _pairingLink(String lockId) async {
    try {
      await _connect(lockId);
    } on BleTransportException catch (e) {
      throw ProvisioningException(switch (e.step) {
        _ when e.serviceMissing => ProvisioningFailure.lockNotFound,
        BleLinkStep.connect => ProvisioningFailure.lockNotFound,
        BleLinkStep.bond ||
        BleLinkStep.notify => ProvisioningFailure.bondingFailed,
        _ => ProvisioningFailure.protocolError,
      }, e.message);
    }
  }

  /// Opens the link to [lockId], each [BleLinkStep] in order and only once
  /// the one before has finished. On any failure the link is closed and a
  /// [BleTransportException] names the step.
  Future<void> _connect(String lockId) async {
    if (_linkedId == lockId && _radio.isConnected) return;
    await _disconnect();
    try {
      await _step(
        BleLinkStep.connect,
        (t) => _radio.connect(lockId, timeout: t),
      );
      await _step(BleLinkStep.bond, (t) => _radio.bond(timeout: t));
      // Let Android's post-encryption background work finish before GATT
      // discovery (BleConfig.postEncryptionSettleDelay, report §IV.2.7).
      await Future<void>.delayed(postEncryptionSettle);
      await _step(
        BleLinkStep.discover,
        (t) => _radio.discoverServices(timeout: t),
      );
      await _step(
        BleLinkStep.notify,
        (t) => _radio.enableNotify(_onNotify, timeout: t),
      );
      await _step(
        BleLinkStep.mtu,
        (t) => _radio.requestMtu(BleConfig.requestedMtu, timeout: t),
      );
      _linkedId = lockId;
    } on Object {
      await _disconnect();
      rethrow;
    }
  }

  Future<void> _step(
    BleLinkStep step,
    Future<Object?> Function(Duration timeout) run,
  ) async {
    final timeout = timeouts.of(step);
    try {
      await run(timeout).timeout(timeout);
    } on TimeoutException {
      throw BleTransportException(
        '${step.label}: quá thời gian chờ (${timeout.inSeconds} s).',
        step: step,
      );
    } on BleServiceMissingException catch (e) {
      throw BleTransportException(
        '${step.label}: thiết bị không có dịch vụ khóa (${e.uuid}).',
        step: step,
        serviceMissing: true,
      );
    } on Object catch (e) {
      throw BleTransportException(
        '${step.label} không thành công (${e.runtimeType}).',
        step: step,
      );
    }
  }

  Future<void> _disconnect() async {
    _linkedId = null;
    _reassembler.reset();
    await _radio.disconnect();
  }

  int get _mtu => _radio.mtu;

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
    if (_linkedId == null || !_radio.isConnected) {
      throw const BleTransportException('Chưa kết nối khóa');
    }
    _reassembler.reset();
    final pending = _pending = Completer<Uint8List>();
    try {
      for (final packet in BleChunking.split(frame, _mtu)) {
        await _radio.write(packet);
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

  /// Complete Local Name the lock advertises: `SLOCK-` and the last two
  /// bytes of its device_id in upper-case hex (`lock_fsm.c`).
  static final lockName = RegExp(
    '^${RegExp.escape(BleConfig.deviceNamePrefix)}[0-9A-F]{4}\$',
  );

  /// A lock among scan results: named `SLOCK-XXXX` and advertising the
  /// Tunnel service UUID. The state flag is the first byte of Manufacturer
  /// Data `0xFFFF`.
  @visibleForTesting
  static DiscoveredLock? lockFromAdvert(BleAdvert advert) {
    if (!lockName.hasMatch(advert.name)) return null;
    final service = BleConfig.serviceUuid.toLowerCase();
    if (!advert.serviceUuids.any((u) => u.toLowerCase() == service)) {
      return null;
    }
    final msd = advert.manufacturerData[BleConfig.manufacturerId];
    final state = msd != null && msd.isNotEmpty && msd[0] == 0x01
        ? LockAdvertisingState.provisionedNormal
        : LockAdvertisingState.unprovisionedSetup;
    return DiscoveredLock(
      id: advert.id,
      name: advert.name,
      state: state,
      rssi: advert.rssi,
    );
  }
}
