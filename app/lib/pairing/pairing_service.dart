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

/// Runs the owner pairing workflow: scan locks, verify the 6-digit OLED
/// passkey, exchange `CMD_PROVISION_INIT` -> `RESP_PROVISION_SEED`, and persist
/// `master_seed` + `device_id` in secure storage.
final class PairingService {
  const PairingService({
    required this.transport,
    required this.credentialStore,
  });

  final LockTransport transport;
  final CredentialStore credentialStore;

  static final _passkeyPattern = RegExp(r'^[0-9]{6}$');

  static bool isValidPasskeyFormat(String passkey) =>
      _passkeyPattern.hasMatch(passkey);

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

  /// Authenticates with the 6-digit OLED [passkey], requests
  /// `RESP_PROVISION_SEED` via `CMD_PROVISION_INIT`, and saves the received
  /// `master_seed` + `device_id` into [credentialStore].
  Future<PairingResult> pairLock({
    required DiscoveredLock lock,
    required String passkey,
  }) async {
    final trimmed = passkey.trim();
    if (!isValidPasskeyFormat(trimmed)) {
      throw const ProvisioningException(
        ProvisioningFailure.invalidPasskey,
        'Passkey phải gồm đúng 6 chữ số hiển thị trên màn hình OLED.',
      );
    }

    final ProvisionSeed seed;
    try {
      seed = await transport.provisionInit(lockId: lock.id, passkey: trimmed);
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
      );
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.protocolError,
        'Dữ liệu khóa nhận được không hợp lệ.',
      );
    }

    try {
      await credentialStore.savePairing(credentials);
    } on Object {
      throw const ProvisioningException(
        ProvisioningFailure.storageFailed,
        'Không lưu được khóa chủ vào bộ nhớ an toàn.',
      );
    }

    if (transport case final MockLockTransport mock) {
      mock.commitProvisioned(lock.id, credentials);
    }

    return PairingResult(
      lockId: lock.id,
      lockName: lock.name,
      credentials: credentials,
    );
  }
}
