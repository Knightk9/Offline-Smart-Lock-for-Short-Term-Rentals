import 'package:flutter_blue_plus/flutter_blue_plus.dart' show License;

/// BLE settings of the real lock, in one place so they are easy to change
/// when the board's firmware changes (SPEC §3.1,
/// `tests/vectors/crypto_vectors_v1.json` `gatt_uuids`).
abstract final class BleConfig {
  /// Tunnel GATT service, advertised as a complete 128-bit UUID.
  static const serviceUuid = '7A100001-4E2B-4C8F-9A3D-8F1C2B3D4E5F';

  /// `RX_CMD`: the app writes command frames here (`ENC_MITM`).
  static const rxCmdUuid = '7A100002-4E2B-4C8F-9A3D-8F1C2B3D4E5F';

  /// `TX_RESP`: the lock notifies reply frames here (`ENC_MITM`).
  static const txRespUuid = '7A100003-4E2B-4C8F-9A3D-8F1C2B3D4E5F';

  /// GAP name prefix of the lock, e.g. `SLOCK-C3D4` (`sl_ble_gatt.h`).
  /// Empty to accept any name; the service UUID already filters the scan.
  static const deviceNamePrefix = 'SLOCK-';

  /// Manufacturer Data company id carrying the state flag (SPEC §3.1).
  static const manufacturerId = 0xFFFF;

  /// MTU the app asks for; at or above [noChunkMtu] frames are not chunked.
  static const requestedMtu = 247;
  static const noChunkMtu = 185;

  /// flutter_blue_plus 2.x licence: free only for personal, nonprofit and
  /// educational use; a for-profit product needs [License.commercial] (paid).
  static const fbpLicense = License.nonprofit;

  static const scanTimeout = Duration(seconds: 6);
  static const connectTimeout = Duration(seconds: 15);

  /// Wait for a full reply (SPEC: fallback chunks time out after 3 s; the
  /// HELLO nonce is valid for 10 s).
  static const replyTimeout = Duration(seconds: 3);

  /// Bonding waits for the owner to type the OLED passkey.
  static const bondTimeout = Duration(seconds: 90);

  /// Pause after bonding has finished and the link is encrypted, before
  /// `discoverServices` (team report §IV.2.7). Right after encryption the
  /// Android Bluetooth stack still runs its own background GATT work (bond
  /// bookkeeping, service cache refresh); starting discovery at once can
  /// collide with it and fail or hang. 500 ms lets it settle.
  static const postEncryptionSettleDelay = Duration(milliseconds: 500);
}
