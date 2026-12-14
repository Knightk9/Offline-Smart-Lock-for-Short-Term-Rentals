import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

final _kPin = deriveKPin(
  MockLockTransport.demoMasterSeed,
  MockLockTransport.demoDeviceId,
);

GuestBook _book([GuestStorage? storage]) =>
    GuestBook(kPin: _kPin, storage: storage ?? MemoryGuestStorage());

Future<IssuedPin> _issue(GuestBook book, String name, String pin) => book.add(
  guestName: name,
  pin: pin,
  type: PinType.duration,
  startHourUtc: 499111,
  durationHours: 24,
  issuedAt: DateTime.utc(2026, 12, 9, 7, 25),
);

/// The records a lock would return after [pins] were typed on its keypad.
Future<List<LogRecord>> _unlocks(
  List<String> pins, {
  int eventCount = 0,
}) async {
  final mock = MockLockTransport(eventCount: eventCount);
  pins.forEach(mock.simulatePinUnlock);
  final result = await syncLogs(mock, MockLockTransport.demoKeys);
  expect(result.isValid, isTrue);
  return result.records;
}

void main() {
  test('pin_short_id is the first 4 bytes of PinHash_8B', () {
    final hash = pinHash8(_kPin, '956481967');
    final hex = hash
        .sublist(0, 4)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    expect(GuestBook.shortIdOf(_kPin, '956481967'), hex);
    expect(hex, hasLength(8));
  });

  test('maps a PIN_UNLOCK record back to the guest who got the PIN', () async {
    final book = _book();
    await _issue(book, 'Anh Minh', '956481967');
    await _issue(book, 'Chị Lan', '503215314');
    final records = await _unlocks(['503215314', '956481967', '111111111']);
    expect(records.map((r) => book.guestFor(r)?.guestName), [
      'Chị Lan',
      'Anh Minh',
      null, // Never issued: shown as "Không rõ".
    ]);
  });

  test('only PIN events are looked up; BLE reuses the field', () async {
    final book = _book();
    final records = await _unlocks(['956481967']);
    final unlock = records.single;
    // Same 4 bytes, but as a BLE_UNLOCK they mean battery voltage.
    final ble = Uint8List.fromList(unlock.raw)..[6] = 0x01;
    final page = Uint8List(6 + 20)
      ..setAll(0, [1, 0, 0, 0, 1, 0])
      ..setAll(6, ble);
    final bleRecord = LogPage.fromPayload(page, flags: 0).records.single;
    await _issue(book, 'Anh Minh', '956481967');
    expect(book.guestFor(unlock)?.guestName, 'Anh Minh');
    expect(book.guestFor(bleRecord), isNull);
  });

  test('the same PIN issued twice maps to the latest guest', () async {
    final book = _book();
    await _issue(book, 'Khách cũ', '956481967');
    await _issue(book, 'Khách mới', '956481967');
    final record = (await _unlocks(['956481967'])).single;
    expect(book.guestFor(record)?.guestName, 'Khách mới');
    expect(book.pins.map((p) => p.guestName), ['Khách mới', 'Khách cũ']);
  });

  test('empty guest name is rejected; names are trimmed', () async {
    final book = _book();
    expect(() => _issue(book, '   ', '956481967'), throwsArgumentError);
    expect(
      (await _issue(book, '  Anh Minh ', '956481967')).guestName,
      'Anh Minh',
    );
  });

  test('saved book survives a restart (memory and file storage)', () async {
    final memory = MemoryGuestStorage();
    await _issue(_book(memory), 'Anh Minh', '956481967');
    final reloaded = _book(memory);
    await reloaded.load();
    expect(reloaded.pins.single.guestName, 'Anh Minh');
    expect(reloaded.pins.single.type, PinType.duration);

    final dir = await Directory.systemTemp.createTemp('guest_book_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = FileGuestStorage(() async => dir);
    await _issue(_book(file), 'Chị Lan', '503215314');
    final fromDisk = _book(FileGuestStorage(() async => dir));
    await fromDisk.load();
    expect(fromDisk.pins.single.guestName, 'Chị Lan');
    expect(
      fromDisk.pins.single.shortId,
      GuestBook.shortIdOf(_kPin, '503215314'),
    );
    expect(File('${dir.path}/issued_pins.json').existsSync(), isTrue);
  });

  test('a corrupt saved file loads as an empty book', () async {
    final book = _book(MemoryGuestStorage('{not json'));
    await book.load();
    expect(book.pins, isEmpty);
  });

  test('mock guest unlocks keep the chain valid across the wrap', () async {
    final mock = MockLockTransport(eventCount: 199);
    mock.simulatePinUnlock('956481967');
    mock.simulatePinUnlock('503215314'); // Overwrites the oldest record.
    final result = await syncLogs(mock, MockLockTransport.demoKeys);
    expect(result.isValid, isTrue);
    expect(result.records, hasLength(LogPage.capacity));
    expect(result.records.first.logId, 1);
    expect(result.records.last.logId, 200);
    final book = _book();
    await _issue(book, 'Chị Lan', '503215314');
    expect(book.guestFor(result.records.last)?.guestName, 'Chị Lan');
  });

  group('acceptedAt follows the lock rules (SPEC §6)', () {
    const start = 499111; // 2026-12-09 07:00 UTC
    DateTime at(int hoursAfterStart, [int minutes = 0]) => DateTime.utc(
      2026,
      12,
      9,
      7,
    ).add(Duration(hours: hoursAfterStart, minutes: minutes));
    IssuedPin pin(PinType type, [int hours = 0]) => IssuedPin(
      guestName: 'Khách',
      pin: '956481967',
      type: type,
      startHourUtc: start,
      durationHours: hours,
      shortId: '00000000',
      issuedAt: at(0),
    );

    test('duration: from start until start + d', () {
      final p = pin(PinType.duration, 72);
      expect(p.acceptedAt(at(0, -1), usedBefore: false), isFalse);
      expect(p.acceptedAt(at(0), usedBefore: false), isTrue);
      expect(p.acceptedAt(at(23, 59), usedBefore: false), isTrue);
      // First entry after 24 h: outside the lock's activation search.
      expect(p.acceptedAt(at(30), usedBefore: false), isFalse);
      expect(p.acceptedAt(at(30), usedBefore: true), isTrue);
      expect(p.acceptedAt(at(72), usedBefore: true), isFalse);
      final short = pin(PinType.duration, 1);
      expect(short.acceptedAt(at(0, 59), usedBefore: false), isTrue);
      expect(short.acceptedAt(at(1), usedBefore: false), isFalse);
    });

    test('one-time: once, within 24 h of start', () {
      final p = pin(PinType.oneTime);
      expect(p.acceptedAt(at(5), usedBefore: false), isTrue);
      expect(p.acceptedAt(at(5), usedBefore: true), isFalse);
      expect(p.acceptedAt(at(24), usedBefore: false), isFalse);
    });

    test('permanent: activate within 24 h, then forever', () {
      final p = pin(PinType.permanent);
      expect(p.acceptedAt(at(-1), usedBefore: false), isFalse);
      expect(p.acceptedAt(at(10), usedBefore: false), isTrue);
      expect(p.acceptedAt(at(24 * 400), usedBefore: false), isFalse);
      expect(p.acceptedAt(at(24 * 400), usedBefore: true), isTrue);
    });
  });

  test('usableAt: newest valid PIN; a used one-time PIN is skipped', () async {
    final book = _book();
    final now = DateTime.utc(2026, 12, 9, 7, 25);
    expect(book.usableAt(now, const []), isNull);
    await _issue(book, 'Anh Minh', '956481967'); // Duration 24 h from 07:00.
    await book.add(
      guestName: 'Chị Lan',
      pin: '503215314',
      type: PinType.oneTime,
      startHourUtc: 499111,
      durationHours: 0,
      issuedAt: now,
    );
    expect(book.usableAt(now, const [])?.guestName, 'Chị Lan');
    final log = await _unlocks(['503215314']);
    expect(book.usableAt(now, log)?.guestName, 'Anh Minh');
    expect(book.usableAt(DateTime.utc(2026, 12, 11), log), isNull);
  });

  test('simulated unlock is stamped with the given time', () async {
    final mock = MockLockTransport();
    final at = DateTime.utc(2026, 12, 14, 9, 41, 7);
    mock.simulatePinUnlock('956481967', at: at);
    final result = await syncLogs(mock, MockLockTransport.demoKeys);
    expect(result.isValid, isTrue);
    expect(result.records.last.timestampUtc, at.millisecondsSinceEpoch ~/ 1000);
  });
}
