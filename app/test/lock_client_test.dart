import 'dart:convert';
import 'dart:io';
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

Map<String, dynamic> _vector(String name) {
  final file = File('../tests/vectors/crypto_vectors_v1.json');
  return (jsonDecode(file.readAsStringSync()) as Map<String, dynamic>)[name]
      as Map<String, dynamic>;
}

/// Plays one recorded session: RESP_NONCE with [nonce], then [reply] to
/// the command, which is kept in [sent].
final class _Recorded implements LockTransport {
  _Recorded(this.nonce, this.reply);
  final Uint8List nonce;
  final Uint8List reply;
  Uint8List? sent;

  @override
  Future<LockHello> hello() async => LockHello.fromPayload(
    Uint8List(26)
      ..setAll(0, nonce)
      ..[17] = 1,
  );

  @override
  Future<Uint8List> command(Uint8List frame) async {
    sent = frame;
    return reply;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Counts HELLOs so tests can check one session per command.
final class _Counting implements LockTransport {
  _Counting(this.inner);
  final MockLockTransport inner;
  int hellos = 0;
  final sent = <Uint8List>[];

  @override
  Future<LockHello> hello() {
    hellos++;
    return inner.hello();
  }

  @override
  Future<Uint8List> command(Uint8List frame) {
    sent.add(frame);
    return inner.command(frame);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final keys = MockLockTransport.demoKeys;

  test('vector_05: GET_LOGS goes out under the HELLO nonce and the '
      'recorded RESP_LOGS page is accepted', () async {
    final g = _vector('vector_05_ble_get_logs_page_6x20b');
    final nonce = _bytes(g['nonce_hex'] as String);
    final transport = _Recorded(
      nonce,
      _bytes(
        (g['resp_logs_page_6_records'] as Map)['full_frame_hex'] as String,
      ),
    );
    final reply = await LockClient(
      transport,
      keys,
    ).send(BleOpcode.cmdGetLogs, [0, 0, 6]);
    final request = BleFrameCodec(keys)
        .decryptBleFrame(rawFrame: transport.sent!, nonce: nonce);
    expect(request.opcode, BleOpcode.cmdGetLogs);
    expect(request.plaintext, [0, 0, 6]);
    expect(reply.frame.opcode, BleOpcode.respLogs);
    expect(
      LogPage.fromPayload(
        reply.frame.plaintext,
        flags: reply.frame.flags,
      ).records.length,
      6,
    );
  });

  test('a page with a flipped bit, or under another nonce, is rejected', () {
    final g = _vector('vector_05_ble_get_logs_page_6x20b');
    final frame = _bytes(
      (g['resp_logs_page_6_records'] as Map)['full_frame_hex'] as String,
    );
    final nonce = _bytes(g['nonce_hex'] as String);
    for (final (n, f) in [
      (nonce, Uint8List.fromList(frame)..[30] ^= 0x01),
      (Uint8List(16), frame),
    ]) {
      expect(
        LockClient(_Recorded(n, f), keys).send(BleOpcode.cmdGetLogs, [0, 0, 6]),
        throwsA(isA<LockReplyException>()),
      );
    }
  });

  test('firmware RESP_ERR becomes LockCommandException with its code', () {
    final err = BleRespErr(
      refOpcode: BleOpcode.cmdGetLogs,
      code: BleErrorCode.storageFail,
    ).toFrame();
    expect(
      LockClient(
        _Recorded(Uint8List(16), err),
        keys,
      ).send(BleOpcode.cmdGetLogs, [0, 0, 6]),
      throwsA(
        isA<LockCommandException>().having(
          (e) => e.code,
          'code',
          BleErrorCode.storageFail,
        ),
      ),
    );
  });

  test('syncLogs opens one HELLO session per page (firmware nonce is '
      'single use)', () async {
    final spy = _Counting(MockLockTransport(eventCount: 20));
    final result = await syncLogs(spy, keys);
    expect(result.records, hasLength(20));
    expect(result.isValid, isTrue);
    expect(spy.hellos, 4); // 6 + 6 + 6 + 2
    for (final frame in spy.sent) {
      expect(frame[1], BleOpcode.cmdGetLogs);
      expect(frame[2] & BleFrameFlag.encrypted, isNonZero);
    }
  });

  test('the mock lock refuses a replayed GET_LOGS frame', () async {
    final mock = MockLockTransport(eventCount: 3);
    final spy = _Counting(mock);
    await LockClient(spy, keys).send(BleOpcode.cmdGetLogs, [0, 0, 6]);
    expect(await mock.command(spy.sent.single), [
      0x01,
      0xFF,
      0x02,
      0x02,
      BleOpcode.cmdGetLogs,
      BleErrorCode.nonceInvalid,
    ]);
  });

  test('logs sealed with other keys are not accepted', () async {
    await expectLater(
      syncLogs(
        MockLockTransport(eventCount: 3),
        BleKeys.derive(Uint8List(32), 1),
      ),
      throwsA(isA<LockCommandException>()),
    );
  });
}
