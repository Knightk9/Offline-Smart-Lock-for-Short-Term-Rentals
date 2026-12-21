import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

void main() {
  test(
    'RESP_NONCE contains a fresh nonce, state, RTC and genesis hash',
    () async {
      final LockTransport transport = MockLockTransport();
      final hello = await transport.hello();
      expect(hello.payload, hasLength(26));
      expect(hello.nonce, hasLength(16));
      expect(
        (await transport.hello()).nonce,
        isNot(orderedEquals(hello.nonce)),
      );
      expect(hello.lockState, 0);
      expect(hello.rtcTrusted, isTrue);
      expect(hello.anchorChainHash, Uint8List(8));
      expect(() => LockHello.fromPayload(Uint8List(18)), throwsFormatException);
    },
  );

  test('RESP_LOGS decodes 6-byte metadata and 20-byte records in LE', () {
    // total_logs = 3, start_idx = 1, count = 1, reserved = 0.
    final payload = Uint8List.fromList([
      3,
      0,
      1,
      0,
      1,
      0,
      0x34,
      0x12,
      4,
      3,
      2,
      1,
      2,
      0,
      9,
      8,
      7,
      6,
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
    ]);
    final page = LogPage.fromPayload(payload, flags: 0x07);
    expect(page.totalLogs, 3);
    expect(page.startIdx, 1);
    expect(page.count, 1);
    expect(page.hasMore, isTrue);
    final record = page.records.single;
    expect(record.raw, payload.sublist(6));
    expect(record.logId, 0x1234);
    expect(record.timestampUtc, 0x01020304);
    expect(record.eventType, 2);
    expect(record.resultCode, 0);
    expect(record.pinShortId, [9, 8, 7, 6]);
    expect(record.chainHash, [1, 2, 3, 4, 5, 6, 7, 8]);
  });

  test('rejects truncated or oversized pages and non-progressing HAS_MORE', () {
    for (final payload in [
      Uint8List(5),
      Uint8List(6 + 19)..setAll(0, [1, 0, 0, 0, 1]),
      Uint8List(6 + 7 * 20)..setAll(0, [7, 0, 0, 0, 7]),
      Uint8List(6)..[0] = 1,
      // start_idx + count runs past total_logs.
      Uint8List(6 + 20)..setAll(0, [1, 0, 1, 0, 1]),
    ]) {
      expect(
        () => LogPage.fromPayload(payload, flags: 0x07),
        throwsFormatException,
      );
    }
  });

  test(
    '50 mock events span nine pages with no missing or repeated IDs',
    () async {
      final transport = MockLockTransport(eventCount: 50);
      final ids = <int>[];
      for (var i = 0; i < 9; i++) {
        final page = await transport.getLogs(ids.length, 6);
        expect(page.totalLogs, 50);
        expect(page.startIdx, ids.length);
        expect(page.count, i == 8 ? 2 : 6);
        expect(page.hasMore, i < 8);
        ids.addAll(page.records.map((record) => record.logId));
      }
      expect(ids, List.generate(50, (i) => i));
      final small = await transport.getLogs(1, 2);
      expect(small.count, 2);
      expect(small.records.first.pinShortId, [0x0e, 0x0f, 0, 0]);
    },
  );

  test('event 201 moves the anchor to the first overwritten record', () async {
    final transport = MockLockTransport(eventCount: 201);
    final hello = await transport.hello();
    expect(hello.anchorChainHash, [
      0x80,
      0x5a,
      0x64,
      0x9d,
      0xf8,
      0x07,
      0xac,
      0xcf,
    ]);
    final page = await transport.getLogs(0, 6);
    expect(page.totalLogs, 200);
    expect(page.startIdx, 0);
    expect(page.records.first.logId, 1);
    expect((await transport.getLogs(199, 6)).records.single.logId, 200);
  });

  test('empty log and invalid page requests', () async {
    final transport = MockLockTransport(eventCount: 0);
    final empty = await transport.getLogs(0, 6);
    expect(empty.records, isEmpty);
    expect(empty.hasMore, isFalse);
    await expectLater(transport.getLogs(-1, 6), throwsRangeError);
    await expectLater(transport.getLogs(1, 6), throwsRangeError);
    await expectLater(transport.getLogs(0, 0), throwsRangeError);
    await expectLater(transport.getLogs(0, 7), throwsRangeError);
  });
}
