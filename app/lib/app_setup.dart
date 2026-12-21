import 'package:flutter/foundation.dart';

import 'crypto/ble_frame.dart';
import 'demo_mode.dart';
import 'crypto/offline_pin.dart';
import 'guests/encrypted_guest_storage.dart';
import 'guests/guest_book.dart';
import 'security/credential_store.dart';
import 'security/secret_store.dart';
import 'transport/flutter_blue_lock_transport.dart';
import 'transport/lock_transport.dart';
import 'transport/mock_lock_transport.dart';

/// What the app runs with: the paired lock's keys, or the demo lock in
/// simulation mode.
final class AppSetup {
  const AppSetup._({
    required this.simulation,
    required this.deviceId,
    required this.keys,
    required this.pinEngine,
    required this.transport,
    required this.guestBook,
    required this.credentialStore,
  });

  /// True until a lock has been paired: demo seed + mock lock. A pairing
  /// with the mock lock is not simulation (it uses its own seed), but its
  /// transport is the mock.
  final bool simulation;
  final int deviceId;

  /// BLE Mode B keys of the paired lock, or of the demo seed.
  final BleKeys keys;
  final OfflinePinEngine pinEngine;
  final LockTransport transport;
  final GuestBook guestBook;
  final CredentialStore credentialStore;
}

/// Reads pairing data from [secrets]. Paired: K_PIN from the stored
/// master_seed. Not paired: the demo seed (simulation mode only). The guest
/// book in [guestFile] is encrypted with a key kept in [secrets].
Future<AppSetup> loadAppSetup({
  required SecretStore secrets,
  required GuestStorage guestFile,
  Duration mockLatency = Duration.zero,
}) async {
  final store = CredentialStore(secrets);
  LockCredentials? paired;
  try {
    paired = await store.load();
  } on Object catch (e) {
    debugPrint('Pairing data unavailable (${e.runtimeType}); simulation mode');
  }

  final deviceId = paired?.deviceId ?? MockLockTransport.demoDeviceId;
  final kPin =
      paired?.kPin ??
      deriveKPin(
        MockLockTransport.demoMasterSeed,
        MockLockTransport.demoDeviceId,
      );

  GuestStorage storage;
  try {
    storage = EncryptedGuestStorage(guestFile, await store.guestBookKey());
  } on Object catch (e) {
    // Never fall back to the plaintext file.
    debugPrint(
      'Secure storage unavailable (${e.runtimeType}); '
      'guest book kept in memory only',
    );
    storage = MemoryGuestStorage();
  }
  final guestBook = GuestBook(kPin: kPin, storage: storage);
  await guestBook.load();

  // BLE remote id of the active lock, to reconnect without a scan.
  String? lockId;
  if (paired != null) {
    try {
      for (final l in await store.pairedLocks()) {
        if (l.deviceId == paired.deviceId) lockId = l.lockId;
      }
    } on Object catch (e) {
      debugPrint('Paired lock list unavailable (${e.runtimeType})');
    }
  }

  return AppSetup._(
    simulation: paired == null,
    deviceId: deviceId,
    keys: paired == null
        ? MockLockTransport.demoKeys
        : BleKeys.derive(paired.masterSeed, paired.deviceId),
    pinEngine: OfflinePinEngine(kPin: kPin),
    transport: switch (paired) {
      // Without the DEMO build flag the mock lock is never used: the real
      // lock over BLE, found by scanning until one is paired.
      _ when !DemoMode.enabled => FlutterBlueLockTransport(lockId: lockId),
      null => MockLockTransport(latency: mockLatency),
      // Paired with the mock lock: rebuild it as paired, not as a real lock.
      LockCredentials(simulated: true) =>
        MockLockTransport(latency: mockLatency)..restorePairing(
          masterSeed: paired.masterSeed,
          deviceId: paired.deviceId,
        ),
      _ => FlutterBlueLockTransport(lockId: lockId),
    },
    guestBook: guestBook,
    credentialStore: store,
  );
}
