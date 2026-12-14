import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../transport/lock_transport.dart';

/// Hash before `log_id = 0` (SPEC §4).
final Uint8List genesisChainHash = Uint8List(8).asUnmodifiableView();

/// Incremental verifier for the 20-byte hash-chained log (SPEC §4).
///
/// Feed records oldest to newest, page after page: the running hash is kept
/// across pages. Each record is checked against the *stored* hash of its
/// predecessor, so one modified byte flags the touched record (and, if the
/// byte is inside `chain_hash`, also the record after it) without hiding
/// later, unrelated breaks.
final class LogChainVerifier {
  LogChainVerifier(Uint8List startHash)
    : _previous = Uint8List.fromList(startHash) {
    if (startHash.length != 8) {
      throw ArgumentError.value(startHash, 'startHash', 'must be 8 bytes');
    }
  }

  Uint8List _previous;
  final _brokenIndexes = <int>[];
  int _checked = 0;

  /// `SHA-256(previous[8] || record[0..11])[0..7]`.
  static Uint8List expectedHash(Uint8List previous, Uint8List record) {
    final digest = sha256.convert([...previous, ...record.take(12)]);
    return Uint8List.fromList(digest.bytes.sublist(0, 8));
  }

  /// Returns whether [record] links to the previous one.
  bool add(LogRecord record) {
    final ok = _equal(expectedHash(_previous, record.raw), record.chainHash);
    if (!ok) _brokenIndexes.add(_checked);
    _previous = Uint8List.fromList(record.chainHash);
    _checked++;
    return ok;
  }

  int get checkedCount => _checked;
  bool get isValid => _brokenIndexes.isEmpty;

  /// Positions (0 = first record fed) that fail. Positions, not `log_id`s,
  /// because a tampered `log_id` cannot be trusted.
  List<int> get brokenIndexes => List.unmodifiable(_brokenIndexes);

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
