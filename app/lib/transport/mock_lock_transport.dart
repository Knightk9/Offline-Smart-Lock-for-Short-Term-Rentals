import 'dart:math';
import 'dart:typed_data';

import '../crypto/offline_pin.dart';
import '../crypto/primitives.dart';
import 'lock_transport.dart';

/// In-memory payloads only. No device connection or BLE authentication.
final class MockLockTransport implements LockTransport {
  /// Demo provisioning data (SPEC §2.1). Public on purpose: mock only.
  static const demoDeviceId = 0xA1B2C3D4;
  static Uint8List get demoMasterSeed =>
      Uint8List.fromList(List.generate(32, (i) => i));

  /// [latency] fakes the BLE round trip once per sync (on `hello`).
  MockLockTransport({int eventCount = 8, this.latency = Duration.zero}) {
    RangeError.checkValueInInterval(eventCount, 0, 0x10000, 'eventCount');
    _oldestLogId = max(0, eventCount - LogPage.capacity);
    var previous = Uint8List(8);
    for (var id = 0; id < eventCount; id++) {
      final record = _sampleRecord(id, previous);
      previous = record.sublist(12);
      if (id < _oldestLogId) {
        _anchor = previous;
      } else {
        _records.add(record);
      }
    }
    _pristineAnchor = _anchor;
    _pristine = [for (final r in _records) Uint8List.fromList(r)];
  }

  final Duration latency;
  final _records = <Uint8List>[];
  late int _oldestLogId;
  Uint8List _anchor = Uint8List(8);
  late Uint8List _pristineAnchor;
  late final List<Uint8List> _pristine;
  final _random = Random(42); // Reproducible demo nonces only.

  @override
  Future<LockHello> hello() async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    final payload = Uint8List(26);
    for (var i = 0; i < 16; i++) {
      payload[i] = _random.nextInt(256);
    }
    payload[16] = 0; // Mock lock state.
    payload[17] = 1; // RTC trusted.
    payload.setRange(18, 26, _anchor);
    return LockHello.fromPayload(payload);
  }

  @override
  Future<LogPage> getLogs(int startIdx, int maxCount) async {
    RangeError.checkValueInInterval(startIdx, 0, _records.length, 'startIdx');
    RangeError.checkValueInInterval(
      maxCount,
      1,
      LogPage.maxRecords,
      'maxCount',
    );
    final count = min(maxCount, _records.length - startIdx);
    final payload = Uint8List(LogPage.headerSize + count * LogRecord.size);
    ByteData.sublistView(payload)
      ..setUint16(0, _records.length, Endian.little)
      ..setUint16(2, startIdx, Endian.little)
      ..setUint8(4, count); // [5] reserved = 0.
    for (var i = 0; i < count; i++) {
      payload.setAll(
        LogPage.headerSize + i * LogRecord.size,
        _records[startIdx + i],
      );
    }
    final more = startIdx + count < _records.length;
    return LogPage.fromPayload(payload, flags: more ? LogPage.hasMoreFlag : 0);
  }

  /// Simulates NVS tampering: XOR one byte of a retained record, where
  /// [index] counts from the oldest retained record.
  void tamperRecord(int index, int byteOffset, {int xor = 0x01}) {
    RangeError.checkValidIndex(index, _records, 'index');
    RangeError.checkValueInInterval(byteOffset, 0, LogRecord.size - 1);
    if (xor & 0xff == 0) throw ArgumentError.value(xor, 'xor');
    _records[index][byteOffset] ^= xor;
  }

  /// Simulates a corrupted `anchor_chain_hash` in NVS.
  void tamperAnchor(int byteOffset, {int xor = 0x01}) {
    RangeError.checkValueInInterval(byteOffset, 0, 7);
    if (xor & 0xff == 0) throw ArgumentError.value(xor, 'xor');
    _anchor = Uint8List.fromList(_anchor)..[byteOffset] ^= xor;
  }

  /// Demo attack: rewrite the first failed PIN attempt as a successful PIN
  /// unlock, so the row looks normal and only the hash chain gives it away.
  /// Without a failed attempt, shift the middle record's timestamp instead.
  /// Returns the tampered index, or null when the log is empty.
  int? simulateTamper() {
    if (_records.isEmpty) return null;
    final index = _records.indexWhere((r) => r[6] == 0x04);
    if (index < 0) {
      final middle = _records.length ~/ 2;
      tamperRecord(middle, 2, xor: 0x3c);
      return middle;
    }
    tamperRecord(index, 6, xor: 0x04 ^ 0x02); // PIN_FAIL -> PIN_UNLOCK
    final code = _records[index][7];
    if (code != 0) tamperRecord(index, 7, xor: code); // result -> OK
    return index;
  }

  /// Demo: a guest types [pin] on the keypad at [at] (lock RTC time; default
  /// 10 minutes after the last record) and the door opens. The lock
  /// appends a PIN_UNLOCK record whose `pin_short_id` is
  /// `PinHash_8B(pin)[0..3]` under the demo K_PIN, chained to the last
  /// record it wrote. Wraps like the real ring buffer at 200 records.
  void simulatePinUnlock(String pin, {DateTime? at}) {
    final kPin = deriveKPin(demoMasterSeed, demoDeviceId);
    final previous = _pristine.isEmpty
        ? _pristineAnchor
        : Uint8List.sublistView(_pristine.last, 12);
    final lastTs = _pristine.isEmpty
        ? 1796800000
        : ByteData.sublistView(_pristine.last).getUint32(2, Endian.little);
    final ts = at == null ? lastTs + 600 : at.millisecondsSinceEpoch ~/ 1000;
    final record = Uint8List(LogRecord.size);
    ByteData.sublistView(record)
      ..setUint16(0, (_oldestLogId + _pristine.length) & 0xffff, Endian.little)
      ..setUint32(2, ts, Endian.little)
      ..setUint8(6, 0x02)
      ..setUint8(7, 0);
    record.setAll(8, pinHash8(kPin, pin).sublist(0, 4));
    record.setRange(12, 20, sha256([...previous, ...record.take(12)]));
    if (_pristine.length == LogPage.capacity) {
      _pristineAnchor = Uint8List.sublistView(_pristine.removeAt(0), 12);
      _anchor = _pristineAnchor;
      _records.removeAt(0);
      _oldestLogId++;
    }
    _pristine.add(record);
    _records.add(Uint8List.fromList(record));
  }

  /// Whether any record or the anchor differs from what the lock wrote.
  bool get isTampered {
    if (!_bytesEqual(_anchor, _pristineAnchor)) return true;
    for (var i = 0; i < _records.length; i++) {
      if (!_bytesEqual(_records[i], _pristine[i])) return true;
    }
    return false;
  }

  /// Undoes every tamper call.
  void restore() {
    _anchor = _pristineAnchor;
    for (var i = 0; i < _records.length; i++) {
      _records[i] = Uint8List.fromList(_pristine[i]);
    }
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Linked fixtures, verified by LogChainVerifier.
  static Uint8List _sampleRecord(int id, Uint8List previous) {
    const events = [0x02, 0x01, 0x04, 0x02, 0x07, 0x03, 0x01, 0x02];
    final event = events[id % events.length];
    final record = Uint8List(LogRecord.size);
    final data = ByteData.sublistView(record)
      ..setUint16(0, id, Endian.little)
      ..setUint32(2, 1796800000 + id * 600, Endian.little)
      ..setUint8(6, event)
      ..setUint8(7, event == 0x04 ? 1 : 0);
    if (event == 0x01) {
      data.setUint16(8, 3854, Endian.little);
    } else if (event == 0x02 || event == 0x07) {
      record.setAll(8, [0x21, 0x43, 0x65, 0x87]);
    }
    final hash = sha256([...previous, ...record.take(12)]);
    record.setRange(12, 20, hash);
    return record;
  }
}
