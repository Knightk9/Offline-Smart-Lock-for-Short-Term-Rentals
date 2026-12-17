import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/logs/log_chain.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

/// Counts calls and lets a test rewrite pages before the app sees them.
final class _SpyTransport implements LockTransport {
  _SpyTransport(this.inner, {this.rewrite});
  final MockLockTransport inner;
  final Uint8List Function(int call, Uint8List payload)? rewrite;
  final starts = <int>[];

  Uint8List? _nonce;
  final _codec = BleFrameCodec(MockLockTransport.demoKeys);

  @override
  Future<LockHello> hello() async {
    final hello = await inner.hello();
    _nonce = Uint8List.fromList(hello.nonce);
    return hello;
  }

  /// Opens the Mode B `RESP_LOGS` like a man in the middle holding the
  /// keys, lets [rewrite] change the payload, and seals it again.
  @override
  Future<Uint8List> command(Uint8List frame) async {
    final reply = await inner.command(frame);
    final nonce = _nonce!;
    final page = _codec.decryptBleFrame(rawFrame: reply, nonce: nonce);
    starts.add(
      ByteData.sublistView(page.plaintext).getUint16(2, Endian.little),
    );
    final payload = Uint8List.fromList(page.plaintext);
    final out = rewrite?.call(starts.length - 1, payload) ?? payload;
    return _codec.encryptBleFrame(
      opcode: page.opcode,
      flags: page.flags,
      nonce: nonce,
      plaintext: out,
    );
  }

  @override
  Future<List<DiscoveredLock>> scanLocks() => inner.scanLocks();

  @override
  Future<void> bond(String lockId) => inner.bond(lockId);

  @override
  Future<ProvisionSeed> provisionInit(String lockId) =>
      inner.provisionInit(lockId);

  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) =>
      inner.provisionConfirm(lockId, frame);

  @override
  Future<Uint8List> unpair(Uint8List frame) => inner.unpair(frame);
}

void main() {
  test('chain hash is SHA-256(prev || record[0..11])[0..7]', () {
    expect(LogChainVerifier.expectedHash(Uint8List(8), Uint8List(20)), [
      0xde,
      0x47,
      0xc9,
      0xb2,
      0x7e,
      0xb8,
      0xd3,
      0x00,
    ]);
    final prev = Uint8List.fromList(List.generate(8, (i) => i + 1));
    final record = Uint8List.fromList(List.generate(20, (i) => i + 9));
    // Bytes 12..19 of the record are ignored: only 1..20 are hashed.
    expect(LogChainVerifier.expectedHash(prev, record), [
      0xe1,
      0x2f,
      0x08,
      0x74,
      0x33,
      0x44,
      0xc0,
      0xea,
    ]);
  });

  test('empty log syncs in one request and is valid', () async {
    final spy = _SpyTransport(MockLockTransport(eventCount: 0));
    final result = await syncLogs(spy, MockLockTransport.demoKeys);
    expect(spy.starts, [0]);
    expect(result.records, isEmpty);
    expect(result.anchorChainHash, genesisChainHash);
    expect(result.isValid, isTrue);
  });

  test('50 logs: 9 pages, start_idx advances by count', () async {
    final spy = _SpyTransport(MockLockTransport(eventCount: 50));
    final result = await syncLogs(spy, MockLockTransport.demoKeys);
    expect(spy.starts, [0, 6, 12, 18, 24, 30, 36, 42, 48]);
    expect(result.records.map((r) => r.logId), List.generate(50, (i) => i));
    expect(result.isValid, isTrue);
  });

  test('event 201: 200 logs verify from the anchor, not genesis', () async {
    final mock = MockLockTransport(eventCount: 201);
    final result = await syncLogs(mock, MockLockTransport.demoKeys);
    expect(result.records, hasLength(200));
    expect(result.records.first.logId, 1);
    expect(result.isValid, isTrue);

    // Starting from genesis instead must fail on the first record.
    final fromGenesis = LogChainVerifier(genesisChainHash);
    expect(fromGenesis.add(result.records.first), isFalse);
  });

  test('flipping any one byte of a record is reported', () async {
    for (var offset = 0; offset < LogRecord.size; offset++) {
      final mock = MockLockTransport(eventCount: 50)..tamperRecord(20, offset);
      final result = await syncLogs(mock, MockLockTransport.demoKeys);
      expect(result.isValid, isFalse, reason: 'byte $offset');
      // Body bytes break record 20; chain_hash bytes break 20 and 21.
      expect(
        result.brokenIndexes,
        offset < 12 ? [20] : [20, 21],
        reason: 'byte $offset',
      );
    }
  });

  test('tampering is caught across page boundaries and at the ends', () async {
    for (final index in [0, 5, 6, 48, 49]) {
      final mock = MockLockTransport(eventCount: 50)
        ..tamperRecord(index, 7, xor: 0x80);
      final result = await syncLogs(mock, MockLockTransport.demoKeys);
      expect(result.brokenIndexes, [index], reason: 'record $index');
    }
  });

  test('corrupted anchor is reported on the oldest record', () async {
    final mock = MockLockTransport(eventCount: 201)..tamperAnchor(3);
    final result = await syncLogs(mock, MockLockTransport.demoKeys);
    expect(result.brokenIndexes, [0]);
  });

  test('a record removed in transit breaks the chain', () async {
    // Drop the 3rd record of page 2 and shift the rest, keeping metadata.
    final spy = _SpyTransport(
      MockLockTransport(eventCount: 12),
      rewrite: (call, payload) {
        if (call != 1) return payload;
        final out = Uint8List.fromList(payload);
        out.setRange(6 + 2 * 20, 6 + 5 * 20, payload, 6 + 3 * 20);
        return out;
      },
    );
    final result = await syncLogs(spy, MockLockTransport.demoKeys);
    expect(result.isValid, isFalse);
    expect(result.brokenIndexes, [8, 11]);
  });

  test('pages whose metadata changes mid-sync are rejected', () async {
    final spy = _SpyTransport(
      MockLockTransport(eventCount: 20),
      rewrite: (call, payload) {
        if (call == 2) payload[0] = 21; // total_logs grows.
        return payload;
      },
    );
    await expectLater(
      syncLogs(spy, MockLockTransport.demoKeys),
      throwsA(isA<LogSyncException>()),
    );
  });

  test('a page echoing the wrong start_idx is rejected', () async {
    final spy = _SpyTransport(
      MockLockTransport(eventCount: 20),
      rewrite: (call, payload) {
        if (call == 1) payload[2] = 0; // Lock replays page 0 as page 1.
        return payload;
      },
    );
    await expectLater(
      syncLogs(spy, MockLockTransport.demoKeys),
      throwsA(isA<LogSyncException>()),
    );
  });

  test('stopping before total_logs is rejected', () async {
    final spy = _SpyTransport(
      MockLockTransport(eventCount: 6),
      rewrite: (call, payload) => payload..[0] = 7,
    );
    await expectLater(
      syncLogs(spy, MockLockTransport.demoKeys),
      throwsA(isA<LogSyncException>()),
    );
  });
}
