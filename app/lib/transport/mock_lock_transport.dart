import 'dart:math';
import 'dart:typed_data';

import '../crypto/ble_frame.dart';
import '../crypto/offline_pin.dart';
import '../crypto/primitives.dart';
import 'lock_transport.dart';

/// In-memory smart lock advertised by [MockLockTransport] during scanning.
final class MockLockDevice {
  MockLockDevice({
    required this.id,
    required this.name,
    required this.deviceId,
    required this.oledPasskey,
    this.state = LockAdvertisingState.unprovisionedSetup,
    this.rssi = -52,
    Uint8List? fixedSeed,
  }) : _fixedSeed = fixedSeed == null ? null : Uint8List.fromList(fixedSeed) {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(oledPasskey)) {
      throw ArgumentError.value(oledPasskey, 'oledPasskey', 'must be 6 digits');
    }
    if (deviceId < 0 || deviceId > 0xFFFFFFFF) {
      throw ArgumentError.value(deviceId, 'deviceId', 'must fit in 32 bits');
    }
    if (fixedSeed != null && fixedSeed.length != ProvisionSeed.seedLength) {
      throw ArgumentError('fixedSeed must be 32 bytes');
    }
  }

  final String id;
  final String name;
  final int deviceId;
  final String oledPasskey;
  LockAdvertisingState state;
  final int rssi;
  final Uint8List? _fixedSeed;

  DiscoveredLock toDiscovered() =>
      DiscoveredLock(id: id, name: name, state: state, rssi: rssi);
}

/// Stands in for the operating system's BLE pairing dialog: shows that
/// [lockName] wants to pair and returns the passkey the user typed, or null
/// if the user cancelled.
typedef MockBondingPrompt = Future<String?> Function(String lockName);

/// In-memory payloads only. No device connection or BLE authentication.
final class MockLockTransport implements LockTransport {
  /// Demo provisioning data (SPEC §2.1). Public on purpose: mock only.
  static const demoDeviceId = 0xA1B2C3D4;
  static Uint8List get demoMasterSeed =>
      Uint8List.fromList(List.generate(32, (i) => i));

  /// Default mock OLED passkey for the default unprovisioned mock lock.
  static const demoOledPasskey = '482915';

  static List<MockLockDevice> _defaultDevices() => [
    MockLockDevice(
      id: '24:6F:28:A1:B2:C3',
      name: 'SmartLock-B2C3',
      deviceId: 0x28A1B2C3,
      oledPasskey: demoOledPasskey,
      state: LockAdvertisingState.unprovisionedSetup,
      rssi: -48,
    ),
    MockLockDevice(
      id: '24:6F:28:DE:AD:02',
      name: 'SmartLock-AD02',
      deviceId: 0x28DEAD02,
      oledPasskey: '193847',
      state: LockAdvertisingState.provisionedNormal,
      rssi: -68,
    ),
    // A second lock in setup mode, so the demo can pair two locks.
    MockLockDevice(
      id: '24:6F:28:C4:D5:E6',
      name: 'SmartLock-D5E6',
      deviceId: 0x28C4D5E6,
      oledPasskey: '275064',
      state: LockAdvertisingState.unprovisionedSetup,
      rssi: -61,
    ),
  ];

  /// [latency] fakes the BLE round trip once per sync or command (on
  /// `hello`; the extra `hello` before each further log page is free), scan,
  /// or provisioning request.
  MockLockTransport({
    int eventCount = 8,
    this.latency = Duration.zero,
    List<MockLockDevice>? scanDevices,
    this.failScan = false,
    this.forcedConfirmErrorCode,
    this.bondingPrompt,
    Random? secureRandom,
  }) : _devices = scanDevices ?? _defaultDevices(),
       _secureRandom = secureRandom ?? Random.secure() {
    RangeError.checkValueInInterval(eventCount, 0, 0x10000, 'eventCount');
    _oldestLogId = max(0, eventCount - LogPage.capacity);
    var previous = Uint8List(8);
    for (var id = 0; id < eventCount; id++) {
      final record = _sampleRecord(id, previous);
      previous = record.sublist(12);
      if (id < _oldestLogId) {
        _anchor = previous;
      } else {
        _records.add(record);
      }
    }
    _pristineAnchor = _anchor;
    _pristine = [for (final r in _records) Uint8List.fromList(r)];
  }

  final Duration latency;
  final List<MockLockDevice> _devices;
  final Random _secureRandom;
  bool failScan;

  /// When set, `CMD_PROVISION_CONFIRM` is answered with this `RESP_ERR`.
  int? forcedConfirmErrorCode;

  /// The device this app is provisioned with, if any.
  MockLockDevice? _paired;

  /// Session nonce from the last [hello]; single-use.
  Uint8List? _sessionNonce;

  /// The last `GET_LOGS` page had `HAS_MORE`: the next [hello] continues a
  /// sync and skips [latency].
  bool _midSync = false;

  /// `rtc_trusted` reported in `RESP_NONCE`; false after [simulateRtcTamper].
  bool get rtcTrusted => _rtcTrusted;
  bool _rtcTrusted = true;

  /// BLE keys of the lock's current seed (demo seed until paired).
  BleKeys get _activeKeys => BleKeys.derive(_activeMasterSeed, _activeDeviceId);

  /// BLE keys of the demo seed (vector_01), used in simulation mode.
  static final demoKeys = BleKeys.derive(demoMasterSeed, demoDeviceId);

  /// Provisioning started by [provisionInit] and awaiting confirmation.
  final _pending = <String, ({ProvisionSeed seed, MockLockDevice device})>{};

  /// The simulated OS pairing dialog used by [bond]. When null the "user"
  /// types the passkey shown on the lock's OLED, so non-UI callers can pair.
  MockBondingPrompt? bondingPrompt;
  final _bonded = <String>{};
  Uint8List _activeMasterSeed = demoMasterSeed;
  int _activeDeviceId = demoDeviceId;

  final _records = <Uint8List>[];
  late int _oldestLogId;
  Uint8List _anchor = Uint8List(8);
  late Uint8List _pristineAnchor;
  late final List<Uint8List> _pristine;
  final _random = Random(42); // Reproducible demo nonces only.

  /// Mock-only helper: passkey currently shown on the simulated lock's OLED.
  String? mockOledPasskeyFor(String lockId) {
    for (final device in _devices) {
      if (device.id == lockId) return device.oledPasskey;
    }
    return null;
  }

  /// Marks [lockId] as provisioned after the app persists [credentials] in
  /// secure storage, and switches mock PIN-unlock simulation to the new keys.

  @override
  Future<List<DiscoveredLock>> scanLocks() async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    if (failScan) {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Không thể quét khóa gần đây. Vui lòng thử lại.',
      );
    }
    return List.unmodifiable(_devices.map((d) => d.toDiscovered()));
  }

  MockLockDevice _device(String lockId) {
    for (final candidate in _devices) {
      if (candidate.id == lockId) return candidate;
    }
    throw const ProvisioningException(
      ProvisioningFailure.lockNotFound,
      'Không tìm thấy khóa đã chọn. Hãy quét lại.',
    );
  }

  /// Mock-only helper: whether the app currently holds a bond with [lockId].
  bool isBonded(String lockId) => _bonded.contains(lockId);

  /// Simulates LE SC passkey-entry bonding: the lock shows its passkey on
  /// the OLED and the "OS" asks the user for it through [bondingPrompt].
  /// The passkey never passes through [provisionInit].
  @override
  Future<void> bond(String lockId) async {
    final device = _device(lockId);
    final prompt = bondingPrompt;
    final typed = prompt == null
        ? device.oledPasskey
        : await prompt(device.name);
    if (typed == null) {
      throw const ProvisioningException(
        ProvisioningFailure.bondingCancelled,
        'Đã huỷ ghép đôi Bluetooth.',
      );
    }
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    if (typed.trim() != device.oledPasskey) {
      _bonded.remove(lockId);
      throw const ProvisioningException(
        ProvisioningFailure.bondingFailed,
        'Ghép đôi Bluetooth thất bại: sai passkey 6 số trên màn hình OLED.',
      );
    }
    _bonded.add(lockId);
  }

  @override
  Future<ProvisionSeed> provisionInit(String lockId) async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    final device = _device(lockId);
    if (!_bonded.contains(lockId)) {
      // A real lock rejects the ENC_MITM characteristic on an unbonded link.
      throw const ProvisioningException(
        ProvisioningFailure.notBonded,
        'Chưa ghép đôi Bluetooth với khóa.',
      );
    }
    if (device.state != LockAdvertisingState.unprovisionedSetup) {
      throw const ProvisioningException(
        ProvisioningFailure.invalidState,
        'Khóa không ở chế độ thiết lập (SETUP).',
        protocolErrorCode: BleErrorCode.invalidState,
      );
    }
    // Build exact 52-byte RESP_PROVISION_SEED (0x81) payload (SPEC §3.3):
    // master_seed[32B] || confirm_nonce[16B] || device_id[4B, uint32_LE]
    final payload = Uint8List(ProvisionSeed.payloadSize);
    final seed =
        device._fixedSeed ??
        Uint8List.fromList(
          List.generate(
            ProvisionSeed.seedLength,
            (_) => _secureRandom.nextInt(256),
          ),
        );
    payload.setRange(0, ProvisionSeed.seedLength, seed);
    for (var i = 0; i < ProvisionSeed.nonceLength; i++) {
      payload[ProvisionSeed.seedLength + i] = _secureRandom.nextInt(256);
    }
    ByteData.sublistView(payload).setUint32(48, device.deviceId, Endian.little);
    final provision = ProvisionSeed.fromPayload(payload);
    _pending[lockId] = (seed: provision, device: device);
    return provision;
  }

  /// Firmware layout: Mode A, `ref_opcode || err_code`.
  static Uint8List _respErr(int refOpcode, int code) =>
      BleRespErr(refOpcode: refOpcode, code: code).toFrame();

  /// Like the firmware: verify the frame under the pending `confirm_nonce`,
  /// check `confirm_magic`, commit, and answer with a Mode B `RESP_OK`.
  /// The nonce is single-use either way.
  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    final pending = _pending.remove(lockId);
    if (pending == null || !_bonded.contains(lockId)) {
      return _respErr(BleOpcode.cmdProvisionConfirm, BleErrorCode.invalidState);
    }
    final forced = forcedConfirmErrorCode;
    if (forced != null) return _respErr(BleOpcode.cmdProvisionConfirm, forced);
    final seed = pending.seed;
    final codec = BleFrameCodec(
      BleKeys.derive(seed.masterSeed, seed.deviceId),
      random: _secureRandom,
    );
    final nonce = seed.confirmNonce;
    final BleDecryptedFrame request;
    try {
      request = codec.decryptBleFrame(rawFrame: frame, nonce: nonce);
    } on BleFrameException catch (e) {
      return _respErr(BleOpcode.cmdProvisionConfirm, e.error.code);
    }
    final magicOk =
        request.plaintext.length == 4 &&
        ByteData.sublistView(request.plaintext).getUint32(0, Endian.little) ==
            provisionConfirmMagic;
    if (request.opcode != BleOpcode.cmdProvisionConfirm || !magicOk) {
      return _respErr(BleOpcode.cmdProvisionConfirm, BleErrorCode.invalidFrame);
    }
    pending.device.state = LockAdvertisingState.provisionedNormal;
    _paired = pending.device;
    _activeMasterSeed = seed.masterSeed;
    _activeDeviceId = seed.deviceId;
    return _respOk(codec, nonce, BleOpcode.cmdProvisionConfirm);
  }

  /// Mock battery reading reported in `RESP_OK`.
  int batteryMv = 3900;

  /// Mock bolt state (`0` locked, `1` unlocked) reported in `RESP_OK`.
  int lockState = 0;

  /// Demo: the motor is stuck, so `CMD_UNLOCK` is refused with
  /// `ERR_MOTOR_JAM` (the firmware's unlock callback failing).
  bool motorJammed = false;

  /// Demo: saving the master PIN fails (`ERR_STORAGE_FAIL`).
  bool masterPinStorageFails = false;

  /// The keypad master PIN last set by `CMD_CHANGE_MASTER_PIN`; null until
  /// the owner sets one. Mock only.
  String? get masterPin => _masterPin;
  String? _masterPin;

  /// `CMD_UNLOCK` accepted so far.
  int get unlockCount => _unlockCount;
  int _unlockCount = 0;

  /// The mock RTC: host time plus the offset set by `CMD_SYNC_TIME`.
  Duration _clockSkew = Duration.zero;
  int get clockUtc =>
      DateTime.now().add(_clockSkew).millisecondsSinceEpoch ~/ 1000;

  Uint8List _respOk(BleFrameCodec codec, Uint8List nonce, int ack) {
    final ok = Uint8List(8);
    ByteData.sublistView(ok)
      ..setUint8(0, ack) // ack_opcode
      ..setUint8(1, lockState)
      ..setUint16(2, batteryMv, Endian.little)
      ..setUint32(4, clockUtc, Endian.little);
    return codec.encryptBleFrame(
      opcode: BleOpcode.respOk,
      flags: BleFrameFlag.isResponse,
      nonce: nonce,
      plaintext: ok,
    );
  }

  /// Mock-only: after an app restart, puts the device with [deviceId] back
  /// into the provisioned state with [masterSeed] (stands in for the lock
  /// remembering its pairing).
  void restorePairing({required Uint8List masterSeed, required int deviceId}) {
    for (final device in _devices) {
      if (device.deviceId == deviceId) {
        device.state = LockAdvertisingState.provisionedNormal;
        _paired = device;
        _bonded.add(device.id);
        break;
      }
    }
    _activeMasterSeed = Uint8List.fromList(masterSeed);
    _activeDeviceId = deviceId;
  }

  /// Mock-only: forgets the pairing on the lock side (back to `SETUP`, bond
  /// removed, demo seed for simulated unlocks). Used to undo a pairing
  /// with the mock lock without `CMD_UNPAIR`.
  void resetPairing() {
    final device = _paired;
    if (device != null) {
      device.state = LockAdvertisingState.unprovisionedSetup;
      _bonded.remove(device.id);
    }
    _paired = null;
    _sessionNonce = null;
    _activeMasterSeed = demoMasterSeed;
    _activeDeviceId = demoDeviceId;
    _blacklist.clear(); // Wiped with the other credentials.
  }

  /// Like the firmware: verify `CMD_UNPAIR` under the session nonce with
  /// the paired keys, check "UNPR", wipe, and acknowledge.
  @override
  Future<Uint8List> unpair(Uint8List frame) async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    final nonce = _sessionNonce;
    _sessionNonce = null;
    if (nonce == null) {
      return _respErr(BleOpcode.cmdUnpair, BleErrorCode.nonceInvalid);
    }
    if (_paired == null) {
      return _respErr(BleOpcode.cmdUnpair, BleErrorCode.invalidState);
    }
    final codec = BleFrameCodec(
      BleKeys.derive(_activeMasterSeed, _activeDeviceId),
      random: _secureRandom,
    );
    final BleDecryptedFrame request;
    try {
      request = codec.decryptBleFrame(rawFrame: frame, nonce: nonce);
    } on BleFrameException catch (e) {
      return _respErr(BleOpcode.cmdUnpair, e.error.code);
    }
    final magicOk =
        request.plaintext.length == 4 &&
        ByteData.sublistView(request.plaintext).getUint32(0, Endian.little) ==
            unpairMagic;
    if (request.opcode != BleOpcode.cmdUnpair || !magicOk) {
      return _respErr(BleOpcode.cmdUnpair, BleErrorCode.invalidFrame);
    }
    final reply = _respOk(codec, nonce, BleOpcode.cmdUnpair);
    resetPairing();
    return reply;
  }

  @override
  Future<LockHello> hello() async {
    final continuing = _midSync;
    _midSync = false;
    if (latency > Duration.zero && !continuing) {
      await Future<void>.delayed(latency);
    }
    final payload = Uint8List(26);
    for (var i = 0; i < 16; i++) {
      payload[i] = _random.nextInt(256);
    }
    payload[16] = 0; // Mock lock state.
    payload[17] = _rtcTrusted ? 1 : 0;
    payload.setRange(18, 26, _anchor);
    _sessionNonce = payload.sublist(0, 16);
    return LockHello.fromPayload(payload);
  }

  /// Mock-only, unencrypted view of one `RESP_LOGS` page; the app reads
  /// pages through [command] (`CMD_GET_LOGS`, Mode B).
  Future<LogPage> getLogs(int startIdx, int maxCount) async =>
      LogPage.fromPayload(
        _logsPayload(startIdx, maxCount),
        flags: startIdx + maxCount < _records.length ? LogPage.hasMoreFlag : 0,
      );

  Uint8List _logsPayload(int startIdx, int maxCount) {
    RangeError.checkValueInInterval(startIdx, 0, _records.length, 'startIdx');
    RangeError.checkValueInInterval(
      maxCount,
      1,
      LogPage.maxRecords,
      'maxCount',
    );
    final count = min(maxCount, _records.length - startIdx);
    final payload = Uint8List(LogPage.headerSize + count * LogRecord.size);
    ByteData.sublistView(payload)
      ..setUint16(0, _records.length, Endian.little)
      ..setUint16(2, startIdx, Endian.little)
      ..setUint8(4, count); // [5] reserved = 0.
    for (var i = 0; i < count; i++) {
      payload.setAll(
        LogPage.headerSize + i * LogRecord.size,
        _records[startIdx + i],
      );
    }
    return payload;
  }

  /// Like the firmware's `dispatch_operational_cmd`: take the session
  /// nonce (single use, wiped before decrypting), verify the frame with the
  /// active keys, then answer under the same nonce.
  @override
  Future<Uint8List> command(Uint8List frame) async {
    final opcode = frame.length >= 2 ? frame[1] : 0;
    final nonce = _sessionNonce;
    _sessionNonce = null;
    if (nonce == null) return _respErr(opcode, BleErrorCode.nonceInvalid);
    final codec = BleFrameCodec(_activeKeys, random: _secureRandom);
    final BleDecryptedFrame request;
    try {
      request = codec.decryptBleFrame(rawFrame: frame, nonce: nonce);
    } on BleFrameException catch (e) {
      return _respErr(opcode, e.error.code);
    }
    final pt = request.plaintext;
    switch (request.opcode) {
      case BleOpcode.cmdGetLogs:
        if (pt.length != 3 || pt[2] == 0) {
          return _respErr(opcode, BleErrorCode.invalidFrame);
        }
        final start = ByteData.sublistView(pt).getUint16(0, Endian.little);
        if (start > _records.length) {
          return _respErr(opcode, BleErrorCode.invalidFrame);
        }
        final count = min(pt[2], LogPage.maxRecords);
        final more =
            start + min(count, _records.length - start) < _records.length;
        _midSync = more;
        return codec.encryptBleFrame(
          opcode: BleOpcode.respLogs,
          flags: BleFrameFlag.isResponse | (more ? BleFrameFlag.hasMore : 0),
          nonce: nonce,
          plaintext: _logsPayload(start, count),
        );
      case BleOpcode.cmdSyncTime:
        // Firmware: unix_utc u32LE || tz_offset_min i16LE, range-checked.
        if (pt.length != 6) return _respErr(opcode, BleErrorCode.invalidFrame);
        final data = ByteData.sublistView(pt);
        final utc = data.getUint32(0, Endian.little);
        final tz = data.getInt16(4, Endian.little);
        if (utc < 1767225600 || tz < -720 || tz > 840) {
          return _respErr(opcode, BleErrorCode.invalidFrame);
        }
        _clockSkew = Duration(
          milliseconds: utc * 1000 - DateTime.now().millisecondsSinceEpoch,
        );
        _rtcTrusted = true;
        return _respOk(codec, nonce, BleOpcode.cmdSyncTime);
      case BleOpcode.cmdBlacklistPin:
        // Firmware: pin_hash[8B] || expire_hour_utc u32LE into Blacklist B
        // (an existing hash only updates its expiry; 32 entries max).
        if (pt.length != 12) return _respErr(opcode, BleErrorCode.invalidFrame);
        final key = _hexOf(pt.sublist(0, 8));
        if (!_blacklist.containsKey(key) &&
            _blacklist.length >= blacklistCapacity) {
          return _respErr(opcode, BleErrorCode.storageFail);
        }
        _blacklist[key] = ByteData.sublistView(pt).getUint32(8, Endian.little);
        _appendRecord(
          0x07,
          0,
          pt.sublist(0, 4),
          at: DateTime.fromMillisecondsSinceEpoch(clockUtc * 1000, isUtc: true),
        );
        return _respOk(codec, nonce, BleOpcode.cmdBlacklistPin);
      case BleOpcode.cmdUnlock:
        // Firmware: exactly 01 00 00 00, else INVALID_FRAME; a failed
        // actuation is MOTOR_JAM. On success lock_state = 1 in RESP_OK and
        // log 0x01 BLE_UNLOCK with short_id = batt_mv u16LE || 00 00.
        if (pt.length != 4 || pt[0] != 0x01) {
          return _respErr(opcode, BleErrorCode.invalidFrame);
        }
        if (motorJammed) return _respErr(opcode, BleErrorCode.motorJam);
        _unlockCount++;
        lockState = 1;
        final shortId = Uint8List(4);
        ByteData.sublistView(shortId).setUint16(0, batteryMv, Endian.little);
        _appendRecord(
          0x01,
          0,
          shortId,
          at: DateTime.fromMillisecondsSinceEpoch(clockUtc * 1000, isUtc: true),
        );
        final reply = _respOk(codec, nonce, BleOpcode.cmdUnlock);
        lockState = 0; // The mock bolt relocks by itself once reported.
        return reply;
      case BleOpcode.cmdChangeMasterPin:
        // Firmware: pin_len (6) || 6 ASCII digits, else INVALID_FRAME; a
        // failed save is STORAGE_FAIL. No log record.
        if (pt.length != 7 ||
            pt[0] != 6 ||
            pt.skip(1).any((c) => c < 0x30 || c > 0x39)) {
          return _respErr(opcode, BleErrorCode.invalidFrame);
        }
        if (masterPinStorageFails) {
          return _respErr(opcode, BleErrorCode.storageFail);
        }
        _masterPin = String.fromCharCodes(pt.skip(1));
        return _respOk(codec, nonce, BleOpcode.cmdChangeMasterPin);
      default:
        return _respErr(opcode, BleErrorCode.invalidFrame);
    }
  }

  /// Simulates NVS tampering: XOR one byte of a retained record, where
  /// [index] counts from the oldest retained record.
  void tamperRecord(int index, int byteOffset, {int xor = 0x01}) {
    RangeError.checkValidIndex(index, _records, 'index');
    RangeError.checkValueInInterval(byteOffset, 0, LogRecord.size - 1);
    if (xor & 0xff == 0) throw ArgumentError.value(xor, 'xor');
    _records[index][byteOffset] ^= xor;
  }

  /// Simulates a corrupted `anchor_chain_hash` in NVS.
  void tamperAnchor(int byteOffset, {int xor = 0x01}) {
    RangeError.checkValueInInterval(byteOffset, 0, 7);
    if (xor & 0xff == 0) throw ArgumentError.value(xor, 'xor');
    _anchor = Uint8List.fromList(_anchor)..[byteOffset] ^= xor;
  }

  /// Demo attack: rewrite the first failed PIN attempt as a successful PIN
  /// unlock, so the row looks normal and only the hash chain gives it away.
  /// Without a failed attempt, shift the middle record's timestamp instead.
  /// Returns the tampered index, or null when the log is empty.
  int? simulateTamper() {
    if (_records.isEmpty) return null;
    final index = _records.indexWhere((r) => r[6] == 0x04);
    if (index < 0) {
      final middle = _records.length ~/ 2;
      tamperRecord(middle, 2, xor: 0x3c);
      return middle;
    }
    tamperRecord(index, 6, xor: 0x04 ^ 0x02); // PIN_FAIL -> PIN_UNLOCK
    final code = _records[index][7];
    if (code != 0) tamperRecord(index, 7, xor: code); // result -> OK
    return index;
  }

  /// Demo: a guest types [pin] on the keypad at [at] (lock RTC time; default
  /// 10 minutes after the last record) and the door opens. The lock
  /// appends a PIN_UNLOCK record whose `pin_short_id` is
  /// `PinHash_8B(pin)[0..3]` under the demo K_PIN, chained to the last
  /// record it wrote. Wraps like the real ring buffer at 200 records.
  /// A revoked PIN is refused and logged as a failed attempt.
  void simulatePinUnlock(String pin, {DateTime? at}) {
    final kPin = deriveKPin(_activeMasterSeed, _activeDeviceId);
    final hash = pinHash8(kPin, pin);
    final revoked = _blacklist.containsKey(_hexOf(hash));
    _appendRecord(
      revoked ? 0x04 : 0x02,
      revoked ? 1 : 0,
      hash.sublist(0, 4),
      at: at,
    );
  }

  /// Blacklist B: `PinHash_8B` (hex) → `expire_hour_utc`.
  final _blacklist = <String, int>{};
  static const blacklistCapacity = 32;

  /// Expiry hour of a revoked PIN hash, or null if it is not blacklisted.
  int? blacklistedUntil(List<int> pinHash8) => _blacklist[_hexOf(pinHash8)];

  static String _hexOf(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// Demo: the RTC backup battery was pulled (SPEC §5, Attack 4). Like the
  /// firmware, the lock stops trusting its clock (`rtc_trusted = false`,
  /// so Duration and One-time PINs are refused until `CMD_SYNC_TIME`) and
  /// logs `0x08 RTC_TAMPER`.
  void simulateRtcTamper({DateTime? at}) {
    _rtcTrusted = false;
    _appendRecord(0x08, 0, Uint8List(4), at: at);
  }

  /// Appends a correctly chained record, as the lock itself would.
  void _appendRecord(
    int eventType,
    int resultCode,
    List<int> shortId, {
    DateTime? at,
  }) {
    final previous = _pristine.isEmpty
        ? _pristineAnchor
        : Uint8List.sublistView(_pristine.last, 12);
    final lastTs = _pristine.isEmpty
        ? 1796800000
        : ByteData.sublistView(_pristine.last).getUint32(2, Endian.little);
    final ts = at == null ? lastTs + 600 : at.millisecondsSinceEpoch ~/ 1000;
    final record = Uint8List(LogRecord.size);
    ByteData.sublistView(record)
      ..setUint16(0, (_oldestLogId + _pristine.length) & 0xffff, Endian.little)
      ..setUint32(2, ts, Endian.little)
      ..setUint8(6, eventType)
      ..setUint8(7, resultCode);
    record.setAll(8, shortId);
    record.setRange(12, 20, sha256([...previous, ...record.take(12)]));
    if (_pristine.length == LogPage.capacity) {
      _pristineAnchor = Uint8List.sublistView(_pristine.removeAt(0), 12);
      _anchor = _pristineAnchor;
      _records.removeAt(0);
      _oldestLogId++;
    }
    _pristine.add(record);
    _records.add(Uint8List.fromList(record));
  }

  /// Whether any record or the anchor differs from what the lock wrote.
  bool get isTampered {
    if (!_bytesEqual(_anchor, _pristineAnchor)) return true;
    for (var i = 0; i < _records.length; i++) {
      if (!_bytesEqual(_records[i], _pristine[i])) return true;
    }
    return false;
  }

  /// Undoes every tamper call.
  void restore() {
    _anchor = _pristineAnchor;
    for (var i = 0; i < _records.length; i++) {
      _records[i] = Uint8List.fromList(_pristine[i]);
    }
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Linked fixtures, verified by LogChainVerifier.
  static Uint8List _sampleRecord(int id, Uint8List previous) {
    const events = [0x02, 0x01, 0x04, 0x02, 0x07, 0x03, 0x01, 0x02];
    final event = events[id % events.length];
    final record = Uint8List(LogRecord.size);
    final data = ByteData.sublistView(record)
      ..setUint16(0, id, Endian.little)
      ..setUint32(2, 1796800000 + id * 600, Endian.little)
      ..setUint8(6, event)
      ..setUint8(7, event == 0x04 ? 1 : 0);
    if (event == 0x01) {
      data.setUint16(8, 3854, Endian.little);
    } else if (event == 0x02 || event == 0x07) {
      record.setAll(8, [0x21, 0x43, 0x65, 0x87]);
    }
    final hash = sha256([...previous, ...record.take(12)]);
    record.setRange(12, 20, hash);
    return record;
  }
}
