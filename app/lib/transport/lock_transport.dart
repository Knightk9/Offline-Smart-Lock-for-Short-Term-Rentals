import 'dart:typed_data';

/// Unified BLE protocol opcodes (SPEC §3.3).
abstract final class BleOpcode {
  static const cmdProvisionInit = 0x01;
  static const respProvisionSeed = 0x81;
  static const cmdProvisionConfirm = 0x02;
  static const cmdUnpair = 0x30;
  static const cmdHello = 0x10;
  static const respNonce = 0x90;
  static const cmdUnlock = 0x20;
  static const cmdSyncTime = 0x21;
  static const cmdGetLogs = 0x22;
  static const cmdChangeMasterPin = 0x23;
  static const cmdBlacklistPin = 0x24;
  static const respLogs = 0xA2;
  static const respOk = 0x80;
  static const respErr = 0xFF;
}

/// `confirm_magic` of `CMD_PROVISION_CONFIRM` (SPEC §3.3), sent uint32_LE.
const provisionConfirmMagic = 0x4F4B3031;

/// `magic` of `CMD_UNPAIR` ("UNPR"), sent uint32_LE.
const unpairMagic = 0x554E5052;

/// BLE protocol error codes carried by `RESP_ERR (0xFF)` (SPEC §3.3).
abstract final class BleErrorCode {
  static const invalidFrame = 0x01;
  static const nonceInvalid = 0x02;
  static const hmacFailed = 0x03;
  static const decryptFailed = 0x04;
  static const invalidState = 0x05;
  static const storageFail = 0x06;
  static const motorJam = 0x07;
  static const rateLimited = 0x08;
}

/// Lock advertising state flag in Manufacturer Data `0xFFFF || StateFlag`
/// (SPEC §3.1).
enum LockAdvertisingState {
  unprovisionedSetup(0x00),
  provisionedNormal(0x01);

  const LockAdvertisingState(this.flag);
  final int flag;
}

/// One smart lock discovered during BLE scanning (SPEC §3.1).
final class DiscoveredLock {
  const DiscoveredLock({
    required this.id,
    required this.name,
    required this.state,
    required this.rssi,
  });

  /// Transport identifier (e.g. BLE MAC address).
  final String id;
  final String name;
  final LockAdvertisingState state;
  final int rssi;

  bool get inSetupMode => state == LockAdvertisingState.unprovisionedSetup;
}

/// `RESP_PROVISION_SEED (0x81)` Mode A payload (SPEC §3.3): 52 bytes
/// `master_seed[32B] || confirm_nonce[16B] || device_id[4B, uint32_LE]`.
/// [toString] never reveals the seed or nonce.
final class ProvisionSeed {
  static const payloadSize = 52;
  static const seedLength = 32;
  static const nonceLength = 16;

  ProvisionSeed.fromPayload(Uint8List bytes)
    : _payload = Uint8List.fromList(bytes) {
    if (bytes.length != payloadSize) {
      throw const FormatException('Invalid RESP_PROVISION_SEED');
    }
  }

  final Uint8List _payload;

  /// Copy of the 32-byte `master_seed`. Never display or log it.
  Uint8List get masterSeed =>
      Uint8List.fromList(Uint8List.sublistView(_payload, 0, seedLength));

  /// Copy of the 16-byte `confirm_nonce` for `CMD_PROVISION_CONFIRM`.
  Uint8List get confirmNonce => Uint8List.fromList(
    Uint8List.sublistView(_payload, seedLength, seedLength + nonceLength),
  );

  int get deviceId =>
      ByteData.sublistView(_payload).getUint32(48, Endian.little);

  String get deviceIdHex =>
      deviceId.toRadixString(16).toUpperCase().padLeft(8, '0');

  @override
  String toString() =>
      'ProvisionSeed(deviceId: 0x$deviceIdHex, masterSeed: <redacted>)';
}

/// Failure category during BLE lock discovery or provisioning.
enum ProvisioningFailure {
  /// OS bonding failed (usually a wrong OLED passkey in the system dialog).
  bondingFailed,

  /// The user dismissed the system pairing dialog.
  bondingCancelled,

  /// A command needing an `ENC_MITM` link was sent before bonding.
  notBonded,

  /// Lock is not in `SETUP` state (`RESP_ERR 0x05 ERR_INVALID_STATE`).
  invalidState,

  /// Selected lock was not found or disconnected.
  lockNotFound,

  /// Lock returned another protocol error or malformed payload.
  protocolError,

  /// `CMD_PROVISION_CONFIRM` was not acknowledged with a valid `RESP_OK`.
  confirmFailed,

  /// Persisting the seed into secure storage failed.
  storageFailed,

  /// Transport does not support BLE provisioning yet.
  unsupported,

  /// The phone cannot scan yet: Bluetooth off, a permission missing or
  /// location off ([ProvisioningException.message] says which).
  bluetoothNotReady,
}

/// Phone settings page that fixes a [ProvisioningFailure.bluetoothNotReady].
enum BleSettingsPage {
  /// This app's page (permissions denied for good).
  app,
  bluetooth,
  location,
}

/// Failure during lock discovery or provisioning. Never contains secrets.
final class ProvisioningException implements Exception {
  const ProvisioningException(
    this.failure,
    this.message, {
    this.protocolErrorCode,
    this.settings,
  });

  final ProvisioningFailure failure;
  final String message;

  /// Optional `RESP_ERR` code (`0x01`..`0x08`, SPEC §3.3).
  final int? protocolErrorCode;

  /// Settings page to offer, when the owner has to change something there.
  final BleSettingsPage? settings;

  @override
  String toString() => 'ProvisioningException($failure): $message';
}

/// Owner operations at the payload boundary (SPEC §3.3).
abstract interface class LockTransport {
  Future<LockHello> hello();

  /// Writes one complete Mode B operational command frame (`0x20`..`0x24`:
  /// UNLOCK, SYNC_TIME, GET_LOGS, CHANGE_MASTER_PIN, BLACKLIST_PIN), MAC'd
  /// under the nonce of the preceding [hello], and returns the raw reply
  /// frame (`RESP_OK`, `RESP_LOGS` or `RESP_ERR`). Like the firmware, the
  /// lock accepts one command per [hello]. Use `LockClient` to build and
  /// verify the frames.
  Future<Uint8List> command(Uint8List frame);

  /// Scans nearby locks advertising the Smart Lock GATT service (SPEC §3.1).
  Future<List<DiscoveredLock>> scanLocks();

  /// OS-level BLE bonding (SPEC §3.1: LE SC + 6-digit passkey on the lock's
  /// OLED + `ENC_MITM`). The passkey is typed into the operating system's
  /// pairing dialog, never into this app. Throws [ProvisioningException]
  /// ([ProvisioningFailure.bondingFailed] / `bondingCancelled`).
  Future<void> bond(String lockId);

  /// Sends `CMD_PROVISION_INIT (0x01)` with an empty Mode A payload over the
  /// bonded link and returns the 52-byte `RESP_PROVISION_SEED (0x81)`
  /// (SPEC §3.3). Requires [bond] first and the lock in `SETUP` state.
  Future<ProvisionSeed> provisionInit(String lockId);

  /// Writes a complete Mode B `CMD_PROVISION_CONFIRM (0x02)` [frame] and
  /// returns the lock's raw reply frame: Mode B `RESP_OK (0x80)` or
  /// `RESP_ERR (0xFF)`. The caller builds and verifies the frames.
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame);

  /// Writes a complete Mode B `CMD_UNPAIR (0x30)` [frame], MAC'd under the
  /// nonce of the preceding [hello], and returns the raw reply frame
  /// (`RESP_OK` or `RESP_ERR`). The lock then wipes its seed, keys and bond.
  Future<Uint8List> unpair(Uint8List frame);
}

/// What a transport with a real radio link adds (TV4 feedback §2, from
/// `sl_ble_gatt.c` / `lock_fsm.c`): while BLE is connected the lock's
/// keypad takes no PIN, and the lock drops a link idle for 15 s. So the app
/// keeps one link for a whole exchange and hangs up as soon as it is done.
abstract interface class LockLink {
  /// Closes the link after a finished exchange: `CMD_HELLO` + one Mode B
  /// command, every `CMD_GET_LOGS` page, or a pairing. The next call
  /// connects again.
  Future<void> endSession();

  /// Removes the phone's OS bond with the lock that just acknowledged
  /// `CMD_UNPAIR`. False when the platform cannot do it from code (iOS):
  /// the owner then has to "Forget this device" in Bluetooth settings, or
  /// pairing again fails (GATT 133).
  Future<bool> forgetBond();

  /// Points later exchanges at one paired lock (its BLE remote id), when
  /// the owner switches locks. Null: find a provisioned lock by scanning.
  void useLock(String? lockId);
}

/// [LockLink.endSession] for transports that have one; never throws.
Future<void> endLockSession(LockTransport transport) async {
  if (transport case final LockLink link) {
    try {
      await link.endSession();
    } on Object {
      // Already gone: the lock hangs up by itself after 15 s.
    }
  }
}

/// RESP_NONCE, including the hash preceding the oldest available log.
final class LockHello {
  LockHello.fromPayload(Uint8List bytes)
    : payload = Uint8List.fromList(bytes).asUnmodifiableView() {
    if (bytes.length != 26 || bytes[17] > 1) {
      throw const FormatException('Invalid RESP_NONCE');
    }
  }

  final Uint8List payload;
  Uint8List get nonce =>
      Uint8List.sublistView(payload, 0, 16).asUnmodifiableView();
  int get lockState => payload[16];
  bool get rtcTrusted => payload[17] == 1;
  Uint8List get anchorChainHash =>
      Uint8List.sublistView(payload, 18).asUnmodifiableView();
}

/// RESP_LOGS. Metadata follows the firmware (`sl_ble_proto.c`) and TV4's
/// vector_05: `total_logs u16 | start_idx u16 | count u8 | reserved u8`, all
/// little-endian. SPEC §3.3 still lists `returned_count | oldest_log_id`;
/// pending a team decision (old parser kept in app/backup/, not committed).
/// HAS_MORE belongs to the frame flags, outside the 6-byte metadata.
final class LogPage {
  static const maxRecords = 6;
  static const capacity = 200;
  static const headerSize = 6;
  static const hasMoreFlag = 0x04;

  const LogPage._(this.totalLogs, this.startIdx, this.records, this.hasMore);

  factory LogPage.fromPayload(Uint8List bytes, {required int flags}) {
    final hasMore = flags & hasMoreFlag != 0;
    if (bytes.length < headerSize) {
      throw const FormatException('Missing RESP_LOGS metadata');
    }
    final data = ByteData.sublistView(bytes);
    final totalLogs = data.getUint16(0, Endian.little);
    final startIdx = data.getUint16(2, Endian.little);
    final count = data.getUint8(4);
    final end = startIdx + count;
    if (totalLogs > capacity ||
        count > maxRecords ||
        end > totalLogs ||
        (hasMore && (count == 0 || end == totalLogs)) ||
        bytes.length != headerSize + count * LogRecord.size) {
      throw const FormatException('Invalid RESP_LOGS page');
    }
    final records = List.generate(count, (i) {
      final offset = headerSize + i * LogRecord.size;
      return LogRecord._(bytes.sublist(offset, offset + LogRecord.size));
    });
    return LogPage._(totalLogs, startIdx, List.unmodifiable(records), hasMore);
  }

  final int totalLogs;

  /// Echo of the request's start index, counted from the oldest retained record.
  final int startIdx;
  final List<LogRecord> records;
  final bool hasMore;
  int get count => records.length;
}

/// Keep the original bytes for subsequent chain verification (SPEC §4).
final class LogRecord {
  static const size = 20;
  LogRecord._(Uint8List bytes) : raw = bytes.asUnmodifiableView();

  final Uint8List raw;
  int get logId => ByteData.sublistView(raw).getUint16(0, Endian.little);
  int get timestampUtc => ByteData.sublistView(raw).getUint32(2, Endian.little);
  int get eventType => raw[6];
  int get resultCode => raw[7];

  /// For BLE events these four bytes encode battery voltage instead.
  Uint8List get pinShortId =>
      Uint8List.sublistView(raw, 8, 12).asUnmodifiableView();

  /// `batt_mv` (uint16_LE) carried by `0x01 BLE_UNLOCK` records (SPEC §4);
  /// null for other events.
  int? get batteryMv => eventType == 0x01
      ? ByteData.sublistView(raw).getUint16(8, Endian.little)
      : null;

  Uint8List get chainHash =>
      Uint8List.sublistView(raw, 12).asUnmodifiableView();
}
