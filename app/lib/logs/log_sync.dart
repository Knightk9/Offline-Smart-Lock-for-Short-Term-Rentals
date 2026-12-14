import 'dart:typed_data';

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
    required this.anchorChainHash,
    required this.records,
    required this.brokenIndexes,
  });

  final Uint8List anchorChainHash;
  final List<LogRecord> records;

  /// Indexes into [records] whose `chain_hash` does not match.
  final List<int> brokenIndexes;

  bool get isValid => brokenIndexes.isEmpty;
}

/// Reads the whole log (SPEC §4): `RESP_NONCE` for the anchor, then
/// `RESP_LOGS` from `start_idx = 0`, advancing by `count` until `HAS_MORE`
/// is clear. Each page must echo the requested `start_idx`. The hash chain runs across page boundaries.
Future<LogSyncResult> syncLogs(LockTransport transport) async {
  final hello = await transport.hello();
  final anchor = Uint8List.fromList(hello.anchorChainHash);
  final verifier = LogChainVerifier(anchor);
  final records = <LogRecord>[];

  int? total;
  while (true) {
    final start = records.length;
    final page = await transport.getLogs(start, LogPage.maxRecords);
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
    anchorChainHash: anchor.asUnmodifiableView(),
    records: List.unmodifiable(records),
    brokenIndexes: verifier.brokenIndexes,
  );
}
