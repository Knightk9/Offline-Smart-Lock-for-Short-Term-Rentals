import 'dart:typed_data';

import '../crypto/ble_frame.dart';
import '../lock/lock_client.dart';
import '../transport/lock_transport.dart';
import 'log_chain.dart';

/// The lock answered with pages that do not form one consistent log.
final class LogSyncException implements Exception {
  const LogSyncException(this.message);
  final String message;

  @override
  String toString() => 'LogSyncException: $message';
}

/// Every retained record, oldest first, plus the chain verification result.
final class LogSyncResult {
  const LogSyncResult._({
    required this.hello,
    required this.anchorChainHash,
    required this.records,
    required this.brokenIndexes,
  });

  /// `RESP_NONCE` of the first page: lock state and `rtc_trusted`.
  final LockHello hello;
  final Uint8List anchorChainHash;
  final List<LogRecord> records;

  /// Indexes into [records] whose `chain_hash` does not match.
  final List<int> brokenIndexes;

  bool get isValid => brokenIndexes.isEmpty;
}

/// Reads the whole log (SPEC §4) with Mode B `CMD_GET_LOGS (0x22)`
/// (`start_idx u16LE | max_count u8`, vector_05). The firmware accepts one
/// command per `CMD_HELLO`, so every page opens a new session; the first
/// `RESP_NONCE` gives the anchor, and a later one with another anchor means
/// the log rolled over mid-sync. Pages are read from `start_idx = 0`,
/// advancing by `count` until `HAS_MORE` is clear, and each must echo the
/// requested `start_idx`. The hash chain runs across page boundaries.
/// All pages share one link, closed once the sync ends (TV4 feedback §2.1).
Future<LogSyncResult> syncLogs(LockTransport transport, BleKeys keys) async {
  try {
    return await _syncLogs(transport, keys);
  } finally {
    await endLockSession(transport);
  }
}

Future<LogSyncResult> _syncLogs(LockTransport transport, BleKeys keys) async {
  final client = LockClient(transport, keys);
  LockHello? first;
  late Uint8List anchor;
  late LogChainVerifier verifier;
  final records = <LogRecord>[];

  int? total;
  while (true) {
    final start = records.length;
    final reply = await client.send(BleOpcode.cmdGetLogs, [
      start & 0xff,
      start >> 8,
      LogPage.maxRecords,
    ]);
    if (first == null) {
      first = reply.hello;
      anchor = Uint8List.fromList(first.anchorChainHash);
      verifier = LogChainVerifier(anchor);
    } else if (!_sameBytes(reply.hello.anchorChainHash, anchor)) {
      throw const LogSyncException('Log changed during sync');
    }
    if (reply.frame.opcode != BleOpcode.respLogs) {
      throw const LogSyncException('Expected RESP_LOGS');
    }
    final LogPage page;
    try {
      page = LogPage.fromPayload(
        reply.frame.plaintext,
        flags: reply.frame.flags,
      );
    } on FormatException catch (e) {
      throw LogSyncException(e.message);
    }
    total ??= page.totalLogs;
    if (page.totalLogs != total) {
      throw const LogSyncException('Log changed during sync');
    }
    if (page.startIdx != start) {
      throw const LogSyncException('Page start_idx does not match request');
    }
    if (records.length + page.count > total) {
      throw const LogSyncException('More records than total_logs');
    }
    for (final record in page.records) {
      verifier.add(record);
      records.add(record);
    }
    if (!page.hasMore) break;
  }
  if (records.length != total) {
    throw const LogSyncException('Missing records at end of log');
  }

  return LogSyncResult._(
    hello: first,
    anchorChainHash: anchor.asUnmodifiableView(),
    records: List.unmodifiable(records),
    brokenIndexes: verifier.brokenIndexes,
  );
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
