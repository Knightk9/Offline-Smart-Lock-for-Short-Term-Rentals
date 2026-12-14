import 'lock_transport.dart';

/// Placeholder for a paired lock until the real BLE transport exists:
/// every call fails, so the log screen shows its error card instead of
/// demo data.
final class BleUnavailableTransport implements LockTransport {
  const BleUnavailableTransport();

  static Never _fail() =>
      throw UnsupportedError('BLE transport is not implemented yet');

  @override
  Future<LockHello> hello() async => _fail();

  @override
  Future<LogPage> getLogs(int startIdx, int maxCount) async => _fail();

  @override
  Future<List<DiscoveredLock>> scanLocks() async => _fail();

  @override
  Future<ProvisionSeed> provisionInit({
    required String lockId,
    required String passkey,
  }) async => _fail();
}
