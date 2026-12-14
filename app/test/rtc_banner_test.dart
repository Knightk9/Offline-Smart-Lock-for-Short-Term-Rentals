import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/screens/log_screen.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

Future<void> _open(WidgetTester tester, MockLockTransport mock) async {
  tester.view.physicalSize = const Size(400, 2400);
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
          transport: mock,
          keys: MockLockTransport.demoKeys,
          guestBook: GuestBook(kPin: kPin, storage: MemoryGuestStorage()),
          clock: () => DateTime.utc(2026, 12, 9, 7, 25),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('pulling the RTC battery: rtc_trusted=false and a chained 0x08 '
      'record', () async {
    final mock = MockLockTransport(eventCount: 5);
    expect((await mock.hello()).rtcTrusted, isTrue);
    mock.simulateRtcTamper(at: DateTime.utc(2026, 12, 9, 7, 25));
    expect(mock.rtcTrusted, isFalse);
    expect(mock.isTampered, isFalse); // The lock wrote it: not log tampering.

    final result = await syncLogs(mock, MockLockTransport.demoKeys);
    expect(result.hello.rtcTrusted, isFalse);
    expect(result.isValid, isTrue);
    expect(result.records, hasLength(6));
    expect(result.records.last.eventType, 0x08);
    expect(
      result.records.last.timestampUtc,
      DateTime.utc(2026, 12, 9, 7, 25).millisecondsSinceEpoch ~/ 1000,
    );
  });

  testWidgets('banner appears only when the lock reports rtc_trusted=false', (
    tester,
  ) async {
    final mock = MockLockTransport();
    await _open(tester, mock);
    expect(find.byKey(const ValueKey('rtc-untrusted')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('rtc-tamper')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('rtc-untrusted')), findsOneWidget);
    expect(
      find.textContaining('không mở được khóa', findRichText: true),
      findsOneWidget,
    );
    // The new 0x08 record is shown with its owner-friendly name.
    expect(find.text('Đồng hồ của khóa bị sai giờ'), findsNWidgets(2));
    // Already untrusted: the demo button is disabled.
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text('Thử tháo pin đồng hồ'),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          )
          .onPressed,
      isNull,
    );
  });
}
