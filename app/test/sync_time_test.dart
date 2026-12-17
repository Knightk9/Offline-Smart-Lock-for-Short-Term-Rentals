import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/lock/lock_client.dart';
import 'package:smart_lock_owner/screens/log_screen.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Map<String, dynamic> _vectors() => jsonDecode(
  File('../tests/vectors/crypto_vectors_v1.json').readAsStringSync(),
) as Map<String, dynamic>;

/// Flips one ciphertext bit of every command on its way to the lock.
final class _FlipBit implements LockTransport {
  _FlipBit(this.inner);
  final MockLockTransport inner;

  @override
  Future<LockHello> hello() => inner.hello();

  @override
  Future<Uint8List> command(Uint8List frame) =>
      inner.command(Uint8List.fromList(frame)..[20] ^= 0x01);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final keys = MockLockTransport.demoKeys;
  final at = DateTime.utc(2026, 12, 9, 7, 25);
  final atUtc = at.millisecondsSinceEpoch ~/ 1000;

  group('vector_03 CMD_SYNC_TIME', () {
    late Map<String, dynamic> v3;
    setUp(
      () => v3 =
          _vectors()['vector_03_ble_cmd_sync_time'] as Map<String, dynamic>,
    );

    test('payload is unix_utc u32LE || tz_offset_min i16LE', () {
      final f = v3['cmd_sync_time'] as Map<String, dynamic>;
      final payload = LockClient.syncTimePayload(
        v3['epoch_utc'] as int,
        v3['tz_offset_min'] as int,
      );
      expect(_hex(payload), f['plaintext_hex']);
    });

    test('frame matches byte for byte; a flipped bit fails the MAC', () {
      final f = v3['cmd_sync_time'] as Map<String, dynamic>;
      final nonce = _bytes(v3['nonce_hex'] as String);
      final codec = BleFrameCodec(keys);
      final frame = codec.encryptBleFrame(
        opcode: BleOpcode.cmdSyncTime,
        flags: 0,
        nonce: nonce,
        plaintext: LockClient.syncTimePayload(
          v3['epoch_utc'] as int,
          v3['tz_offset_min'] as int,
        ),
        iv: _bytes(f['iv_hex'] as String),
      );
      expect(_hex(frame), f['full_frame_hex']);
      expect(v3['expected_tamper_error'], 'ERR_HMAC_FAILED');
      expect(
        () => codec.decryptBleFrame(
          rawFrame: _bytes(v3['tampered_ciphertext_1bit_hex'] as String),
          nonce: nonce,
        ),
        throwsA(
          isA<BleFrameException>().having(
            (e) => e.error,
            'error',
            BleFrameError.hmacFailed,
          ),
        ),
      );
    });
  });

  test('vector_02 RESP_OK reads ack, lock_state, batt_mv, unix_utc', () {
    final ok =
        ((_vectors()['vector_02_ble_cmd_unlock_and_provisioning']
                    as Map<String, dynamic>)['unlock_session']
                as Map<String, dynamic>)['resp_ok']
            as Map<String, dynamic>;
    final s = LockStatus.parse(_bytes(ok['plaintext_hex'] as String));
    expect(s.ackOpcode, BleOpcode.cmdUnlock);
    expect(s.lockState, LockStatus.unlocked);
    expect(s.batteryMv, 3854);
    expect(s.unixUtc, 0x6B18FE00);
  });

  test('times before 2026 or offsets out of range are not sent', () {
    expect(
      () => LockClient.syncTimePayload(LockClient.minValidUtc - 1, 0),
      throwsRangeError,
    );
    expect(() => LockClient.syncTimePayload(atUtc, 841), throwsRangeError);
    expect(() => LockClient.syncTimePayload(atUtc, -721), throwsRangeError);
  });

  test(
    'mock lock: sync restores rtc_trusted and answers with its status',
    () async {
      final mock = MockLockTransport()..simulateRtcTamper(at: at);
      expect((await mock.hello()).rtcTrusted, isFalse);
      final status = await LockClient(mock, keys).syncTime(at);
      expect(status.ackOpcode, BleOpcode.cmdSyncTime);
      expect(status.lockState, LockStatus.locked);
      expect(status.batteryMv, 3900);
      expect((status.unixUtc - atUtc).abs(), lessThanOrEqualTo(1));
      expect((await mock.hello()).rtcTrusted, isTrue);
    },
  );

  test('a tampered SYNC_TIME is refused with ERR_HMAC_FAILED', () async {
    final mock = MockLockTransport()..simulateRtcTamper(at: at);
    await expectLater(
      LockClient(_FlipBit(mock), keys).syncTime(at),
      throwsA(
        isA<LockCommandException>().having(
          (e) => e.code,
          'code',
          BleErrorCode.hmacFailed,
        ),
      ),
    );
    expect(mock.rtcTrusted, isFalse);
  });

  testWidgets('Đồng bộ giờ shows battery and lock state, clears the banner', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final mock = MockLockTransport()..simulateRtcTamper(at: at);
    final kPin = deriveKPin(
      MockLockTransport.demoMasterSeed,
      MockLockTransport.demoDeviceId,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LogScreen(
            transport: mock,
            keys: keys,
            guestBook: GuestBook(kPin: kPin, storage: MemoryGuestStorage()),
            clock: () => at,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rtc-untrusted')), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-battery')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('sync-time')));
    await tester.pumpAndSettle();

    expect(find.text('Đã đồng bộ giờ cho khóa.'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('lock-state'))).data,
      'Đang khóa',
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('lock-battery'))).data,
      '3,90 V',
    );
    expect(find.byKey(const ValueKey('lock-clock')), findsOneWidget);
    expect(find.byKey(const ValueKey('rtc-untrusted')), findsNothing);
  });
}
