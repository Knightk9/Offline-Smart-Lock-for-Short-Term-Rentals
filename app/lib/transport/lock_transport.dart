import 'dart:typed_data';

/// Owner operations at the payload boundary (SPEC §3.3).
abstract interface class LockTransport {
  Future<LockHello> hello();

  /// [startIdx] is a zero-based offset from the oldest retained record.
  Future<LogPage> getLogs(int startIdx, int maxCount);
}

/// RESP_NONCE, including the hash preceding the oldest available log.
final class LockHello {
  LockHello.fromPayload(Uint8List bytes)
    : payload = Uint8List.fromList(bytes).asUnmodifiableView() {
    if (bytes.length != 26 || bytes[17] > 1) {
      throw const FormatException('Invalid RESP_NONCE');
    }
  }

  final Uint8List payload;
  Uint8List get nonce =>
      Uint8List.sublistView(payload, 0, 16).asUnmodifiableView();
  int get lockState => payload[16];
  bool get rtcTrusted => payload[17] == 1;
  Uint8List get anchorChainHash =>
      Uint8List.sublistView(payload, 18).asUnmodifiableView();
}

/// RESP_LOGS. Metadata follows the firmware (`sl_ble_proto.c`) and TV4's
/// vector_05: `total_logs u16 | start_idx u16 | count u8 | reserved u8`, all
/// little-endian. SPEC §3.3 still lists `returned_count | oldest_log_id`;
/// pending a team decision (old parser kept in app/backup/, not committed).
/// HAS_MORE belongs to the frame flags, outside the 6-byte metadata.
final class LogPage {
  static const maxRecords = 6;
  static const capacity = 200;
  static const headerSize = 6;
  static const hasMoreFlag = 0x04;

  const LogPage._(this.totalLogs, this.startIdx, this.records, this.hasMore);

  factory LogPage.fromPayload(Uint8List bytes, {required int flags}) {
    final hasMore = flags & hasMoreFlag != 0;
    if (bytes.length < headerSize) {
      throw const FormatException('Missing RESP_LOGS metadata');
    }
    final data = ByteData.sublistView(bytes);
    final totalLogs = data.getUint16(0, Endian.little);
    final startIdx = data.getUint16(2, Endian.little);
    final count = data.getUint8(4);
    final end = startIdx + count;
    if (totalLogs > capacity ||
        count > maxRecords ||
        end > totalLogs ||
        (hasMore && (count == 0 || end == totalLogs)) ||
        bytes.length != headerSize + count * LogRecord.size) {
      throw const FormatException('Invalid RESP_LOGS page');
    }
    final records = List.generate(count, (i) {
      final offset = headerSize + i * LogRecord.size;
      return LogRecord._(bytes.sublist(offset, offset + LogRecord.size));
    });
    return LogPage._(totalLogs, startIdx, List.unmodifiable(records), hasMore);
  }

  final int totalLogs;

  /// Echo of the request's start index, counted from the oldest retained record.
  final int startIdx;
  final List<LogRecord> records;
  final bool hasMore;
  int get count => records.length;
}

/// Keep the original bytes for subsequent chain verification (SPEC §4).
final class LogRecord {
  static const size = 20;
  LogRecord._(Uint8List bytes) : raw = bytes.asUnmodifiableView();

  final Uint8List raw;
  int get logId => ByteData.sublistView(raw).getUint16(0, Endian.little);
  int get timestampUtc => ByteData.sublistView(raw).getUint32(2, Endian.little);
  int get eventType => raw[6];
  int get resultCode => raw[7];

  /// For BLE events these four bytes encode battery voltage instead.
  Uint8List get pinShortId =>
      Uint8List.sublistView(raw, 8, 12).asUnmodifiableView();
  Uint8List get chainHash =>
      Uint8List.sublistView(raw, 12).asUnmodifiableView();
}
