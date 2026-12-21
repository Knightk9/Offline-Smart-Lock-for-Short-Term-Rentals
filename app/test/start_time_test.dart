import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

/// 2026-12-09 07:25 UTC, i.e. T = 499111 (same hour as offline_pin_test).
DateTime _clock() => DateTime.utc(2026, 12, 9, 7, 25);
const _t = 499111;

final _kPin = deriveKPin(
  MockLockTransport.demoMasterSeed,
  MockLockTransport.demoDeviceId,
);

String _two(int v) => v.toString().padLeft(2, '0');

/// Local wall-clock time of the start of UTC hour [t], as the note shows it.
DateTime _localOf(int t) =>
    DateTime.fromMillisecondsSinceEpoch(t * 3600000, isUtc: true).toLocal();

String _hms(DateTime t) =>
    '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

String _grouped(String pin) =>
    '${pin.substring(0, 3)} ${pin.substring(3, 6)} ${pin.substring(6)}';

const _hour = ValueKey('start-hour');
const _minute = ValueKey('start-minute');
const _second = ValueKey('start-second');
const _note = ValueKey('start-hour-note');

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    OwnerApp(
      transport: MockLockTransport(),
      pinEngine: OfflinePinEngine(kPin: _kPin),
      deviceId: MockLockTransport.demoDeviceId,
      guestBook: GuestBook(kPin: _kPin, storage: MemoryGuestStorage()),
      clock: _clock,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, Key key, String text) async {
  final field = find.byKey(key);
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
  await tester.pumpAndSettle();
}

String _noteText(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(_note)).data!;

Finder get _generateButton => find.byKey(const ValueKey('generate-pin'));

bool _canGenerate(WidgetTester tester) =>
    tester.widget<ButtonStyleButton>(_generateButton).onPressed != null;

Future<void> _generate(WidgetTester tester) async {
  await tester.ensureVisible(_generateButton);
  await tester.tap(_generateButton);
  await tester.pumpAndSettle();
  // Scroll back so the PIN card is built and on screen.
  await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('start time is three number boxes, no clock dial', (
    tester,
  ) async {
    await _open(tester);
    final start = _localOf(_t);
    for (final (key, value) in [
      (_hour, start.hour),
      (_minute, start.minute),
      (_second, start.second),
    ]) {
      final field = tester.widget<TextField>(find.byKey(key));
      expect(field.controller!.text, _two(value));
      expect(field.keyboardType, TextInputType.number);
    }
    expect(
      _noteText(tester),
      'Khóa tính theo giờ: PIN có hiệu lực từ ${_hms(start)}',
    );

    // The day tile opens the date picker only; no time dial follows.
    await tester.ensureVisible(find.byKey(const ValueKey('start-day')));
    await tester.tap(find.byKey(const ValueKey('start-day')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
    expect(find.byType(TimePickerDialog), findsNothing);
    expect(find.byKey(_hour), findsOneWidget);
  });

  testWidgets('minutes and seconds inside the hour keep the same PIN', (
    tester,
  ) async {
    await _open(tester);
    final start = _localOf(_t);
    // Whole-, half- and quarter-hour zones: +14 min and 59 s stay in hour T.
    await _type(tester, _minute, '${start.minute + 14}');
    await _type(tester, _second, '59');
    expect(
      _noteText(tester),
      'Khóa tính theo giờ: PIN có hiệu lực từ ${_hms(start)}',
    );
    await _type(tester, const ValueKey('guest-name'), 'Khách A');
    await _generate(tester);
    // Same 24 h vector as offline_pin_test: the typed minutes changed nothing.
    expect(find.text('956 481 967'), findsOneWidget);

    // Another hour is another T, hence another PIN.
    final otherT = start.hour < 23 ? _t + 1 : _t - 1;
    final other = _localOf(otherT);
    await _type(tester, _hour, '${other.hour}');
    expect(find.text('956 481 967'), findsNothing);
    expect(
      _noteText(tester),
      'Khóa tính theo giờ: PIN có hiệu lực từ ${_hms(other)}',
    );
    await _generate(tester);
    final expected = OfflinePinEngine(kPin: _kPin).generateOfflinePin(
      deviceId: MockLockTransport.demoDeviceId,
      startHourUtc: otherT,
      durationHours: 24,
      type: PinType.duration,
    );
    expect(find.text(_grouped(expected)), findsOneWidget);
  });

  testWidgets('out-of-range time disables Tạo PIN until fixed', (tester) async {
    await _open(tester);
    await _type(tester, const ValueKey('guest-name'), 'Khách A');
    expect(_canGenerate(tester), isTrue);

    await _type(tester, _hour, '24');
    expect(find.text('0–23'), findsOneWidget);
    expect(_canGenerate(tester), isFalse);
    expect(_noteText(tester), 'Nhập giờ 0–23, phút và giây 0–59');
    expect(find.text('Nhập giờ bắt đầu hợp lệ'), findsOneWidget);
    await _type(tester, _hour, '23');
    expect(find.text('0–23'), findsNothing);
    expect(_canGenerate(tester), isTrue);

    await _type(tester, _minute, '60');
    expect(find.text('0–59'), findsOneWidget);
    expect(_canGenerate(tester), isFalse);
    await _type(tester, _minute, '0');

    await _type(tester, _second, '');
    expect(find.text('0–59'), findsOneWidget);
    expect(_canGenerate(tester), isFalse);

    // Only digits get in, at most two.
    await _type(tester, _second, '4x5');
    expect(
      tester.widget<TextField>(find.byKey(_second)).controller!.text,
      '45',
    );
    expect(_canGenerate(tester), isTrue);
    expect(_noteText(tester), startsWith('Khóa tính theo giờ: '));
  });
}
