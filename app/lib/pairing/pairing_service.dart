import 'dart:typed_data';

import '../crypto/ble_frame.dart';
import '../security/credential_store.dart';
import '../transport/lock_transport.dart';
import '../transport/mock_lock_transport.dart';

/// Result of a completed pairing flow. [toString] never includes `master_seed`.
final class PairingResult {
  const PairingResult({
    required this.lockId,
    required this.lockName,
    required this.credentials,
  });

  final String lockId;
  final String lockName;
  final LockCredentials credentials;

  int get deviceId => credentials.deviceId;
  String get deviceIdHex => credentials.deviceIdHex;

  @override
  String toString() =>
      'PairingResult(lockName: $lockName, deviceId: 0x$deviceIdHex)';
}

/// Outcome of [PairingService.unpair]. The phone side is always wiped.
final class UnpairResult {
  const UnpairResult({
    required this.simulated,
    required this.lockNotified,
    this.bondRemoved = false,
  });

  /// The pairing was with the mock lock (no `CMD_UNPAIR` needed).
  final bool simulated;

  /// A real lock acknowledged `CMD_UNPAIR` with `RESP_OK`. When false for a
  /// real lock, it still holds the old seed and must be reset by hand.
  final bool lockNotified;

  /// The phone's Bluetooth bond with the lock was removed from code. When
  /// false for a real lock, the owner should forget the lock in Bluetooth
  /// settings before pairing it again.
  final bool bondRemoved;
}

/// Runs the owner pairing workflow: scan locks, bond at the OS level (the
/// 6-digit OLED passkey goes into the system pairing dialog, never into this
/// app), exchange `CMD_PROVISION_INIT` -> `RESP_PROVISION_SEED`, persist
/// `master_seed` + `device_id` in secure storage, then send
/// `CMD_PROVISION_CONFIRM`. Pairing succeeds only on a verified `RESP_OK`;
/// on any later failure the saved seed is wiped again.
final class PairingService {
  const PairingService({
    required this.transport,
    required this.credentialStore,
  });

  final LockTransport transport;
  final CredentialStore credentialStore;

  /// Discovers nearby Smart Lock devices (SPEC §3.1).
  Future<List<DiscoveredLock>> scanLocks() async {
    try {
      return await transport.scanLocks();
    } on ProvisioningException {
      rethrow;
    } on UnsupportedError {
      throw const ProvisioningException(
        ProvisioningFailure.unsupported,
        'Chức năng quét BLE chưa khả dụng trên kết nối hiện tại.',
      );
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Quét khóa thất bại. Vui lòng thử lại.',
      );
    }
  }

  /// Bonds with [lock] (OS passkey dialog), requests `RESP_PROVISION_SEED`
  /// via an empty `CMD_PROVISION_INIT`, saves `master_seed` + `device_id`
  /// into [credentialStore], and confirms with `CMD_PROVISION_CONFIRM`.
  Future<PairingResult> pairLock({required DiscoveredLock lock}) async {
    try {
      return await _pairLock(lock);
    } finally {
      await endLockSession(transport);
    }
  }

  Future<PairingResult> _pairLock(DiscoveredLock lock) async {
    try {
      await transport.bond(lock.id);
    } on ProvisioningException {
      rethrow;
    } on UnsupportedError {
      throw const ProvisioningException(
        ProvisioningFailure.unsupported,
        'Chức năng ghép đôi BLE chưa khả dụng trên kết nối hiện tại.',
      );
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.bondingFailed,
        'Ghép đôi Bluetooth thất bại. Vui lòng thử lại.',
      );
    }

    final ProvisionSeed seed;
    try {
      seed = await transport.provisionInit(lock.id);
    } on ProvisioningException {
      rethrow;
    } on UnsupportedError {
      throw const ProvisioningException(
        ProvisioningFailure.unsupported,
        'Chức năng ghép đôi BLE chưa khả dụng trên kết nối hiện tại.',
      );
    } on FormatException {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Gói tin RESP_PROVISION_SEED không hợp lệ.',
      );
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Không nhận được khóa chủ từ thiết bị. Vui lòng thử lại.',
      );
    }

    final LockCredentials credentials;
    try {
      credentials = LockCredentials(
        deviceId: seed.deviceId,
        masterSeed: seed.masterSeed,
        simulated: transport is MockLockTransport,
      );
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Dữ liệu khóa nhận được không hợp lệ.',
      );
    }

    try {
      await credentialStore.savePairing(
        credentials,
        name: lock.name,
        lockId: lock.id,
      );
    } on Object {
      // A half-written pairing must not survive.
      await _forgetQuietly(credentials.deviceId);
      throw const ProvisioningException(
        ProvisioningFailure.storageFailed,
        'Không lưu được khóa chủ vào bộ nhớ an toàn.',
      );
    }

    // SPEC §3.3: the seed is stored first, then confirmed. Without a valid
    // RESP_OK the lock has not committed, so the stored seed is useless.
    try {
      await _confirm(lock.id, seed);
    } on ProvisioningException {
      await _forgetQuietly(credentials.deviceId);
      rethrow;
    }

    return PairingResult(
      lockId: lock.id,
      lockName: lock.name,
      credentials: credentials,
    );
  }

  Future<void> _forgetQuietly(int deviceId) async {
    try {
      await credentialStore.forget(deviceId);
    } on Object {
      // Nothing more to do; load() treats a half pairing as unpaired.
    }
  }

  static const _confirmFailedMessage =
      'Khóa không xác nhận ghép đôi (CMD_PROVISION_CONFIRM). Đã xoá khóa chủ '
      'vừa lưu, hãy thử ghép đôi lại.';

  Future<void> _confirm(String lockId, ProvisionSeed seed) async {
    final codec = BleFrameCodec(BleKeys.derive(seed.masterSeed, seed.deviceId));
    final nonce = seed.confirmNonce;
    final magic = Uint8List(4)
      ..buffer.asByteData().setUint32(0, provisionConfirmMagic, Endian.little);
    final Uint8List reply;
    try {
      reply = await transport.provisionConfirm(
        lockId,
        codec.encryptBleFrame(
          opcode: BleOpcode.cmdProvisionConfirm,
          flags: 0,
          nonce: nonce,
          plaintext: magic,
        ),
      );
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.confirmFailed,
        _confirmFailedMessage,
      );
    }

    if (BleRespErr.isRespErr(reply)) {
      // Firmware layout `ref_opcode || err_code`; an error for another
      // command, or any other layout, still fails but without a code.
      final err = BleRespErr.tryParse(reply);
      final code = err != null && err.refOpcode == BleOpcode.cmdProvisionConfirm
          ? err.code
          : null;
      throw ProvisioningException(
        ProvisioningFailure.confirmFailed,
        code == null
            ? _confirmFailedMessage
            : 'Khóa từ chối CMD_PROVISION_CONFIRM (mã lỗi 0x'
                  '${code.toRadixString(16).toUpperCase().padLeft(2, '0')}). '
                  'Đã xoá khóa chủ vừa lưu, hãy thử ghép đôi lại.',
        protocolErrorCode: code,
      );
    }

    try {
      final ok = codec.decryptBleFrame(rawFrame: reply, nonce: nonce);
      if (ok.opcode == BleOpcode.respOk &&
          ok.flags & BleFrameFlag.isResponse != 0 &&
          ok.plaintext.length == 8 &&
          ok.plaintext[0] == BleOpcode.cmdProvisionConfirm) {
        return;
      }
    } on BleFrameException {
      // Falls through: a forged or garbled RESP_OK is a failure.
    }
    throw const ProvisioningException(
      ProvisioningFailure.confirmFailed,
      _confirmFailedMessage,
    );
  }

  /// Undoes the pairing with [deviceId] (default: the active lock). The
  /// transport must reach that lock: with several locks the app makes it
  /// the active one first. A real lock gets `CMD_UNPAIR` ("UNPR", Mode B under a
  /// fresh `CMD_HELLO` nonce); a mock pairing is reset on the mock instead.
  /// The seed, device id and mock flag are then always removed from secure
  /// storage, even if the lock could not be reached.
  ///
  /// Order (TV4 feedback §2.2): the lock's `RESP_OK` is verified first, then
  /// the seed is wiped, then the OS bond is removed, then the link closed.
  /// The lock drops its own bond ~200 ms after sending `RESP_OK`.
  Future<UnpairResult> unpair({int? deviceId}) async {
    try {
      return await _unpair(deviceId);
    } finally {
      await endLockSession(transport);
    }
  }

  Future<UnpairResult> _unpair(int? deviceId) async {
    LockCredentials? paired;
    try {
      paired = deviceId == null
          ? await credentialStore.load()
          : await credentialStore.loadLock(deviceId);
    } on Object {
      paired = null; // Unreadable: nothing to send, just wipe it.
    }

    var notified = false;
    final simulated = paired?.simulated ?? false;
    if (paired != null && !simulated) {
      notified = await _sendUnpair(paired);
    } else if (transport case final MockLockTransport mock) {
      mock.resetPairing();
    }

    try {
      await credentialStore.forget(paired?.deviceId ?? deviceId);
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.storageFailed,
        'Không xoá được khóa chủ khỏi bộ nhớ an toàn. Vẫn đang ghép đôi.',
      );
    }
    var bondRemoved = false;
    if (notified) {
      if (transport case final LockLink link) {
        try {
          bondRemoved = await link.forgetBond();
        } on Object {
          bondRemoved = false;
        }
      }
    }
    return UnpairResult(
      simulated: simulated,
      lockNotified: notified,
      bondRemoved: bondRemoved,
    );
  }

  Future<bool> _sendUnpair(LockCredentials paired) async {
    try {
      final codec = BleFrameCodec(
        BleKeys.derive(paired.masterSeed, paired.deviceId),
      );
      final nonce = (await transport.hello()).nonce;
      final magic = Uint8List(4)
        ..buffer.asByteData().setUint32(0, unpairMagic, Endian.little);
      final reply = await transport.unpair(
        codec.encryptBleFrame(
          opcode: BleOpcode.cmdUnpair,
          flags: 0,
          nonce: Uint8List.fromList(nonce),
          plaintext: magic,
        ),
      );
      final ok = codec.decryptBleFrame(
        rawFrame: reply,
        nonce: Uint8List.fromList(nonce),
      );
      return ok.opcode == BleOpcode.respOk &&
          ok.flags & BleFrameFlag.isResponse != 0 &&
          ok.plaintext.length == 8 &&
          ok.plaintext[0] == BleOpcode.cmdUnpair;
    } on Object {
      return false; // Unreachable, RESP_ERR, or a reply that fails its MAC.
    }
  }
}
