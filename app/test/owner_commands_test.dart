// CMD_UNLOCK (vector_02) and CMD_CHANGE_MASTER_PIN (vector_04, TV4
// feedback §1.4): payloads, frames byte for byte, and the mock lock.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/lock/lock_client.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Map<String, dynamic> _vector(String name) =>
    (jsonDecode(
          File('../tests/vectors/crypto_vectors_v1.json').readAsStringSync(),
        ) as Map<String, dynamic>)[name]
        as Map<String, dynamic>;

final _keys = MockLockTransport.demoKeys;

/// Hands out the vector's IV, so the client builds the vector's frame.
final class _Iv implements Random {
  _Iv(this.bytes);
  final Uint8List bytes;
  var _i = 0;
  @override
  int nextInt(int max) => bytes[_i++ % bytes.length];
  @override
  bool nextBool() => throw UnimplementedError();
  @override
  double nextDouble() => throw UnimplementedError();
}

/// A lock that answers one scripted session: RESP_NONCE, then [reply] once
/// the expected frame arrives.
final class _Scripted implements LockTransport {
  _Scripted({required this.nonce, required this.reply});
  final Uint8List nonce;
  final Uint8List Function(Uint8List frame) reply;
  Uint8List? sent;

  @override
  Future<LockHello> hello() async =>
      LockHello.fromPayload(Uint8List(26)..setAll(0, nonce));

  @override
  Future<Uint8List> command(Uint8List frame) async {
    sent = frame;
    return reply(frame);
  }

  @override
  Future<List<DiscoveredLock>> scanLocks() => throw UnimplementedError();
  @override
  Future<void> bond(String lockId) => throw UnimplementedError();
  @override
  Future<ProvisionSeed> provisionInit(String lockId) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> unpair(Uint8List frame) => throw UnimplementedError();
}

Matcher _refused(int code) =>
    isA<LockCommandException>().having((e) => e.code, 'code', code);

void main() {
  group('vector_02 CMD_UNLOCK', () {
    final v = _vector('vector_02_ble_cmd_unlock_and_provisioning');
    final s = v['unlock_session'] as Map<String, dynamic>;
    final cmd = s['cmd_unlock'] as Map<String, dynamic>;
    final ok = s['resp_ok'] as Map<String, dynamic>;
    final nonce = _bytes(s['nonce_hex'] as String);

    test('payload is 01 00 00 00', () {
      expect(_hex(LockClient.unlockPayload()), cmd['plaintext_hex']);
    });

    test(
      'the client sends the vector frame and reads the vector RESP_OK',
      () async {
        final lock = _Scripted(
          nonce: nonce,
          reply: (_) => _bytes(ok['full_frame_hex'] as String),
        );
        final status = await LockClient(
          lock,
          _keys,
          random: _Iv(_bytes(cmd['iv_hex'] as String)),
        ).unlock();
        expect(_hex(lock.sent!), cmd['full_frame_hex']);
        expect(lock.sent!.length, cmd['total_bytes']);
        // 20 01 0e0f 00fe186b
        expect(status.ackOpcode, BleOpcode.cmdUnlock);
        expect(status.lockState, LockStatus.unlocked);
        expect(status.batteryMv, 0x0f0e);
        expect(status.unixUtc, 0x6b18fe00);
      },
    );

    test('the vector RESP_OK under another nonce is rejected', () async {
      final other = Uint8List.fromList(nonce)..[0] ^= 1;
      final lock = _Scripted(
        nonce: other,
        reply: (_) => _bytes(ok['full_frame_hex'] as String),
      );
      await expectLater(
        LockClient(lock, _keys).unlock(),
        throwsA(isA<LockReplyException>()),
      );
    });

    test('a RESP_OK for another command is rejected', () async {
      final codec = BleFrameCodec(_keys);
      final lock = _Scripted(
        nonce: nonce,
        reply: (_) => codec.encryptBleFrame(
          opcode: BleOpcode.respOk,
          flags: BleFrameFlag.isResponse,
          nonce: nonce,
          plaintext: Uint8List.fromList([
            BleOpcode.cmdSyncTime,
            1,
            0,
            0,
            0,
            0,
            0,
            0,
          ]),
        ),
      );
      await expectLater(
        LockClient(lock, _keys).unlock(),
        throwsA(isA<LockReplyException>()),
      );
    });

    test('the mock lock: unlocks, logs 0x01 with the battery, refuses a '
        'stuck motor and a bad payload', () async {
      final mock = MockLockTransport();
      final client = LockClient(mock, _keys);
      final status = await client.unlock();
      expect(status.ackOpcode, BleOpcode.cmdUnlock);
      expect(status.lockState, LockStatus.unlocked);
      expect(status.batteryMv, mock.batteryMv);
      expect(mock.unlockCount, 1);
      final logs = await syncLogs(mock, _keys);
      expect(logs.records.last.eventType, 0x01);
      expect(logs.records.last.batteryMv, mock.batteryMv);
      expect(logs.brokenIndexes, isEmpty);

      mock.motorJammed = true;
      await expectLater(
        client.unlock(),
        throwsA(_refused(BleErrorCode.motorJam)),
      );
      expect(mock.unlockCount, 1);

      mock.motorJammed = false;
      await expectLater(
        client.sendForOk(BleOpcode.cmdUnlock, const [0x02, 0, 0, 0]),
        throwsA(_refused(BleErrorCode.invalidFrame)),
      );
      await expectLater(
        client.sendForOk(BleOpcode.cmdUnlock, const [0x01, 0, 0]),
        throwsA(_refused(BleErrorCode.invalidFrame)),
      );
      expect(mock.unlockCount, 1);
    });
  });

  group('vector_04 CMD_CHANGE_MASTER_PIN', () {
    final v = _vector('vector_04_ble_cmd_blacklist_pin');
    final sample = v['cmd_change_master_pin_sample'] as Map<String, dynamic>;
    final f = sample['frame'] as Map<String, dynamic>;
    final pin = sample['new_pin_ascii'] as String;
    final nonce = _bytes(sample['nonce_hex'] as String);

    test('payload is pin_len 0x06 || 6 ASCII digits (7 bytes)', () {
      final payload = LockClient.changeMasterPinPayload(pin);
      expect(_hex(payload), f['plaintext_hex']);
      expect(payload, hasLength(7));
    });

    test('the client sends the vector frame byte for byte', () async {
      final codec = BleFrameCodec(_keys);
      final lock = _Scripted(
        nonce: nonce,
        reply: (_) => codec.encryptBleFrame(
          opcode: BleOpcode.respOk,
          flags: BleFrameFlag.isResponse,
          nonce: nonce,
          plaintext: Uint8List.fromList([
            BleOpcode.cmdChangeMasterPin,
            0,
            0x3c,
            0x0f,
            0,
            0,
            0,
            0,
          ]),
        ),
      );
      final status = await LockClient(
        lock,
        _keys,
        random: _Iv(_bytes(f['iv_hex'] as String)),
      ).changeMasterPin(pin);
      expect(_hex(lock.sent!), f['full_frame_hex']);
      expect(lock.sent!.length, f['total_bytes']);
      expect(status.ackOpcode, BleOpcode.cmdChangeMasterPin);
    });

    test('only 6 ASCII digits are sent, and the PIN is never echoed', () {
      for (final bad in ['12345', '1234567', '12a456', ' 123456', '١٢٣٤٥٦']) {
        expect(
          () => LockClient.changeMasterPinPayload(bad),
          throwsA(
            isA<ArgumentError>().having(
              (e) => '$e',
              'message',
              isNot(contains(bad.trim())),
            ),
          ),
          reason: bad,
        );
      }
    });

    test('the mock lock stores it, writes no log, and reports a failed '
        'save', () async {
      final mock = MockLockTransport();
      final client = LockClient(mock, _keys);
      final before = (await syncLogs(mock, _keys)).records.length;
      final status = await client.changeMasterPin(pin);
      expect(status.ackOpcode, BleOpcode.cmdChangeMasterPin);
      expect(mock.masterPin, pin);
      expect((await syncLogs(mock, _keys)).records, hasLength(before));

      mock.masterPinStorageFails = true;
      await expectLater(
        client.changeMasterPin('111111'),
        throwsA(_refused(BleErrorCode.storageFail)),
      );
      expect(mock.masterPin, pin);

      mock.masterPinStorageFails = false;
      await expectLater(
        client.sendForOk(BleOpcode.cmdChangeMasterPin, [
          5,
          ...'12345'.codeUnits,
          0x30,
        ]),
        throwsA(_refused(BleErrorCode.invalidFrame)),
      );
    });
  });
}
