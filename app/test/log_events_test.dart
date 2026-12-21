import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/logs/log_events.dart';
import 'package:smart_lock_owner/screens/log_screen.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

LogRecord _record(int event, {int mv = 0}) {
  final payload = Uint8List(LogPage.headerSize + LogRecord.size);
  ByteData.sublistView(payload)
    ..setUint16(0, 1, Endian.little)
    ..setUint8(4, 1)
    ..setUint8(LogPage.headerSize + 6, event)
    ..setUint16(LogPage.headerSize + 8, mv, Endian.little);
  return LogPage.fromPayload(payload, flags: 0).records.single;
}

/// Same lock data as the mock, but not a mock: stands for a real lock.
final class _RealLike implements LockTransport {
  final inner = MockLockTransport();
  @override
  Future<LockHello> hello() => inner.hello();
  @override
  Future<Uint8List> command(Uint8List f) => inner.command(f);
  @override
  Future<List<DiscoveredLock>> scanLocks() => inner.scanLocks();
  @override
  Future<void> bond(String id) => inner.bond(id);
  @override
  Future<ProvisionSeed> provisionInit(String id) => inner.provisionInit(id);
  @override
  Future<Uint8List> provisionConfirm(String id, Uint8List f) =>
      inner.provisionConfirm(id, f);
  @override
  Future<Uint8List> unpair(Uint8List f) => inner.unpair(f);
}

Future<String> _logText(WidgetTester tester, LockTransport transport) async {
  tester.view.physicalSize = const Size(360, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final kPin = deriveKPin(
    MockLockTransport.demoMasterSeed,
    MockLockTransport.demoDeviceId,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LogScreen(
          transport: transport,
          keys: MockLockTransport.demoKeys,
          guestBook: GuestBook(kPin: kPin, storage: MemoryGuestStorage()),
          clock: () => DateTime.utc(2026, 12, 9, 7, 25),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data ?? '')
      .join('\n');
}

void main() {
  test('event names are plain Vietnamese, no protocol names', () {
    for (var e = 0x01; e <= 0x09; e++) {
      final text = describeLogEvent(e);
      final code = RegExp(r'[A-Z]+_[A-Z]+|0x|LOCKOUT|TAMPER|BLE|RTC');
      expect(text.title, isNot(contains(code)));
      expect(text.note ?? '', isNot(contains(code)));
    }
    expect(describeLogEvent(0x42).title, 'Hoạt động khác');
  });

  test('lockout, rejected BLE command, clock tamper and forced door are '
      'alerts with an explanation where it helps', () {
    for (final e in [0x05, 0x06, 0x08, 0x09]) {
      expect(describeLogEvent(e).alert, isTrue, reason: '$e');
    }
    for (final e in [0x01, 0x02, 0x03, 0x04, 0x07]) {
      expect(describeLogEvent(e).alert, isFalse, reason: '$e');
    }
    expect(describeLogEvent(0x05).title, contains('tạm khóa'));
    expect(describeLogEvent(0x08).note, contains('đồng bộ giờ'));
  });

  test('batt_mv is read only from phone-unlock records (0x01)', () {
    expect(_record(0x01, mv: 3854).batteryMv, 3854);
    expect(_record(0x02, mv: 3854).batteryMv, isNull);
    expect(demoLogDetails(_record(0x01, mv: 3854)), 'Mã 0x01 · Pin 3854 mV');
    expect(demoLogDetails(_record(0x08)), 'Mã 0x08');
  });

  testWidgets('demo mode (mock lock) shows event code and mV', (tester) async {
    final text = await _logText(tester, MockLockTransport());
    expect(text, contains('Mã 0x01 · Pin 3854 mV'));
    expect(text, contains('Mã 0x02'));
  });

  testWidgets('a real lock hides event codes and mV', (tester) async {
    final text = await _logText(tester, _RealLike());
    expect(text, contains('Mở khóa qua điện thoại'));
    expect(text, isNot(contains('mV')));
    expect(text, isNot(contains('Mã 0x')));
  });
}
