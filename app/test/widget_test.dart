import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

/// 2026-12-09 07:25 UTC, i.e. T = 499111 (same hour as offline_pin_test).
DateTime _clock() => DateTime.utc(2026, 12, 9, 7, 25);

final _kPin = deriveKPin(
  MockLockTransport.demoMasterSeed,
  MockLockTransport.demoDeviceId,
);

OwnerApp _app(MockLockTransport transport, {GuestBook? guests}) => OwnerApp(
  transport: transport,
  pinEngine: OfflinePinEngine(kPin: _kPin),
  deviceId: MockLockTransport.demoDeviceId,
  guestBook: guests ?? GuestBook(kPin: _kPin, storage: MemoryGuestStorage()),
  clock: _clock,
);

Future<void> _generate(WidgetTester tester, {String guest = 'Khách A'}) async {
  await tester.enterText(find.byKey(const ValueKey('guest-name')), guest);
  final button = find.byIcon(Icons.password_rounded);
  await tester.scrollUntilVisible(
    button,
    100,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(button);
  await tester.pumpAndSettle();
  // Scroll back so the PIN card is on screen.
  await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
}

void main() {
  testWidgets('generate a PIN, browse both log pages and return', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(MockLockTransport()));
    await tester.pumpAndSettle();
    expect(find.text('Chế độ demo'), findsOneWidget);
    expect(find.text('Chưa tạo PIN'), findsOneWidget);
    await _generate(tester);
    await tester.pumpAndSettle();
    expect(find.text('956 481 967'), findsOneWidget); // Duration, 24 h
    await tester.tap(find.text('Một lần'));
    await tester.pumpAndSettle();
    expect(find.text('956 481 967'), findsNothing);
    expect(find.text('Chưa tạo PIN'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Nhập sai PIN'), findsOneWidget);
    expect(find.text('Mục 1–6 / 8'), findsOneWidget);
    expect(find.text('Nhật ký nguyên vẹn'), findsOneWidget);
    // Newest first: page 1 holds records 7..2, top to bottom.
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('log-7'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('log-6'))).dy),
    );
    expect(find.byKey(const ValueKey('log-1')), findsNothing);
    final next = find.byTooltip('Trang sau');
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Mục 7–8 / 8'), findsOneWidget);
    expect(find.text('Nhập sai PIN'), findsNothing);
    await tester.tap(find.byTooltip('Trang trước'));
    await tester.pumpAndSettle();
    expect(find.text('Mục 1–6 / 8'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.dialpad_rounded));
    await tester.pumpAndSettle();
    await _generate(tester);
    await tester.pumpAndSettle();
    expect(find.text('503 215 314'), findsOneWidget); // One-time
  });

  testWidgets('empty mock shows no paging controls', (tester) async {
    await tester.pumpWidget(_app(MockLockTransport(eventCount: 0)));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Chưa có hoạt động nào.'), findsOneWidget);
    expect(find.byTooltip('Trang sau'), findsNothing);
  });

  testWidgets('demo tamper turns the banner red, marks the record, restores', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(MockLockTransport()));
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký nguyên vẹn'), findsOneWidget);
    expect(find.text('8 mục, không có dấu hiệu bị sửa'), findsOneWidget);
    expect(find.textContaining('hash'), findsNothing);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);

    await tester.tap(find.text('Thử sửa nhật ký'));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký nguyên vẹn'), findsNothing);
    expect(find.text('Nhật ký đã bị sửa'), findsOneWidget);
    expect(find.text('1 mục có dấu hiệu bị chỉnh sửa'), findsOneWidget);
    // The failed attempt (record 2) now reads as a normal PIN unlock, with a
    // success icon, yet the chain still flags it.
    final tampered = find.byKey(const ValueKey('log-2'));
    expect(find.text('Nhập sai PIN'), findsNothing);
    expect(
      find.descendant(of: tampered, matching: find.text('Mở khóa bằng PIN')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: tampered,
        matching: find.byIcon(Icons.check_circle_outline),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: tampered,
        matching: find.byIcon(Icons.warning_amber_rounded),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    final tile = tester.widget<ListTile>(
      find.descendant(of: tampered, matching: find.byType(ListTile)),
    );
    final context = tester.element(tampered);
    expect(tile.tileColor, Theme.of(context).colorScheme.errorContainer);

    await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Khôi phục nhật ký gốc'));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký nguyên vẹn'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.text('Nhập sai PIN'), findsOneWidget);
    expect(find.text('Thử sửa nhật ký'), findsOneWidget);
  });

  testWidgets('opens the page holding the first broken record', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final mock = MockLockTransport(eventCount: 50)..tamperRecord(20, 3);
    await tester.pumpWidget(_app(mock));
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký đã bị sửa'), findsOneWidget);
    // Record 20 of 0..49 is row 30 when newest comes first.
    expect(find.text('Mục 25–30 / 50'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('log-20')),
        matching: find.byIcon(Icons.warning_amber_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Có dấu hiệu bị chỉnh sửa'),
      findsAtLeastNWidgets(1),
    );
  });

  testWidgets('PIN screen: duration picker, permanent PIN with leading zero', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(MockLockTransport()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('duration')), '672');
    await tester.pumpAndSettle();
    expect(find.text('28 ngày · tối đa 672 giờ'), findsOneWidget);
    await _generate(tester);
    await tester.pumpAndSettle();
    expect(find.text('150 759 067'), findsOneWidget); // 672 h
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pin-hero')),
        matching: find.textContaining('đến 06/01/2027'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Vĩnh viễn'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('duration')), findsNothing);
    await _generate(tester);
    await tester.pumpAndSettle();
    expect(find.text('009 485 750'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pin-hero')),
        matching: find.textContaining('Không hết hạn'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('duration is typed in hours, 1 to 672', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(MockLockTransport()));
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('duration'));
    FilledButton button() => tester.widget<FilledButton>(
      find.ancestor(
        of: find.byIcon(Icons.password_rounded),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );

    for (final bad in ['0', '673', '']) {
      await tester.enterText(field, bad);
      await tester.pumpAndSettle();
      expect(find.text('Nhập số giờ từ 1 đến 672'), findsOneWidget, reason: bad);
      expect(button().onPressed, isNull, reason: bad);
    }
    // Digits only, at most three of them.
    await tester.enterText(field, '12a34');
    await tester.pumpAndSettle();
    expect(find.text('123'), findsOneWidget);

    await tester.enterText(field, '1');
    await tester.pumpAndSettle();
    expect(find.text('1 giờ · tối đa 672 giờ'), findsOneWidget);
    expect(button().onPressed, isNotNull);

    await tester.enterText(field, '36');
    await tester.pumpAndSettle();
    expect(find.text('1 ngày 12 giờ · tối đa 672 giờ'), findsOneWidget);
    await _generate(tester);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pin-hero')),
        matching: find.textContaining('PIN Có thời hạn'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'PIN type SegmentedButton fills width with 3 equal segments on one row at 360dp',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(MockLockTransport()));
      await tester.pumpAndSettle();

      final segmentedFinder = find.byType(SegmentedButton<PinType>);
      expect(segmentedFinder, findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);

      final fieldRect = tester.getRect(
        find.byKey(const ValueKey('guest-name')),
      );
      final segmentedRect = tester.getRect(segmentedFinder);
      expect(segmentedRect.left, closeTo(fieldRect.left, 0.01));
      expect(segmentedRect.right, closeTo(fieldRect.right, 0.01));
      expect(segmentedRect.width, closeTo(fieldRect.width, 0.01));

      final segmentButtons = find.descendant(
        of: segmentedFinder,
        matching: find.byType(TextButton),
      );
      expect(segmentButtons, findsNWidgets(3));

      final rects = [
        for (var i = 0; i < 3; i++) tester.getRect(segmentButtons.at(i)),
      ];
      final expectedWidth = segmentedRect.width / 3;
      for (final rect in rects) {
        expect(rect.width, closeTo(expectedWidth, 0.01));
        expect(rect.top, closeTo(rects.first.top, 0.01));
        expect(rect.bottom, closeTo(rects.first.bottom, 0.01));
      }
      expect(rects[0].right, closeTo(rects[1].left, 0.01));
      expect(rects[1].right, closeTo(rects[2].left, 0.01));

      // Labels stay inside their segments on a single row and selection works.
      final labels = ['Có thời hạn', 'Một lần', 'Vĩnh viễn'];
      for (var i = 0; i < labels.length; i++) {
        final labelRect = tester.getRect(find.text(labels[i]));
        expect(labelRect.left, greaterThanOrEqualTo(rects[i].left));
        expect(labelRect.right, lessThanOrEqualTo(rects[i].right));
        expect(labelRect.top, greaterThanOrEqualTo(rects[i].top));
        expect(labelRect.bottom, lessThanOrEqualTo(rects[i].bottom));
      }

      expect(
        tester.widget<SegmentedButton<PinType>>(segmentedFinder).selected,
        {PinType.duration},
      );
      await tester.tap(find.text('Một lần'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SegmentedButton<PinType>>(segmentedFinder).selected,
        {PinType.oneTime},
      );
      await tester.tap(find.text('Vĩnh viễn'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SegmentedButton<PinType>>(segmentedFinder).selected,
        {PinType.permanent},
      );
    },
  );

  testWidgets('guest name is required, saved, and shown in the log', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final storage = MemoryGuestStorage();
    final book = GuestBook(kPin: _kPin, storage: storage);
    await tester.pumpWidget(_app(MockLockTransport(), guests: book));
    await tester.pumpAndSettle();

    // No name: no PIN, nothing saved.
    await tester.tap(find.byIcon(Icons.password_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Nhập tên khách trước khi tạo PIN'), findsOneWidget);
    expect(find.text('Chưa tạo PIN'), findsOneWidget);
    expect(book.pins, isEmpty);

    await _generate(tester, guest: 'Anh Minh');
    await tester.pumpAndSettle();
    expect(find.text('956 481 967'), findsOneWidget);
    expect(find.text('PIN Có thời hạn · Anh Minh'), findsOneWidget);
    expect(book.pins.single.pin, '956481967');
    expect(storage.data, contains('Anh Minh'));

    String subtitle(int i) => tester
        .widgetList<Text>(
          find.descendant(
            of: find.byKey(ValueKey('log-$i')),
            matching: find.byType(Text),
          ),
        )
        .last
        .data!;

    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    // Mock fixtures: PIN events with PINs this phone never issued.
    expect(subtitle(7), startsWith('Không rõ · ')); // PIN_UNLOCK
    expect(subtitle(2), startsWith('Không rõ · ')); // PIN_FAIL
    expect(subtitle(6), isNot(contains('Không rõ'))); // BLE: no guest
    expect(
      find.text('Hãy tạo một mã PIN còn hạn để thử khách mở khóa.'),
      findsNothing,
    );

    await tester.tap(find.text('Thử khách mở khóa'));
    await tester.pumpAndSettle();
    // The new record is on top of page 1, stamped with the current time.
    expect(find.text('Mục 1–6 / 9'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('log-8'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('log-7'))).dy),
    );
    final now = _clock().toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    expect(
      subtitle(8),
      startsWith(
        'Anh Minh · ${two(now.day)}/${two(now.month)}/${now.year} '
        '${two(now.hour)}:${two(now.minute)}',
      ),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('log-8')),
        matching: find.text('Mở khóa bằng PIN'),
      ),
      findsOneWidget,
    );
    expect(find.text('Nhật ký nguyên vẹn'), findsOneWidget);
  });

  testWidgets('guest unlock is disabled without a PIN valid right now', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final book = GuestBook(kPin: _kPin, storage: MemoryGuestStorage());
    const nowHour = 499111; // _clock() is 07:25 of this hour.
    Future<void> issue(String name, int start, int hours) => book.add(
      guestName: name,
      pin: '00000000${name.length}',
      type: PinType.duration,
      startHourUtc: start,
      durationHours: hours,
      issuedAt: _clock(),
    );
    await issue('Chưa tới', nowHour + 2, 24); // Starts later today.
    await issue('Hết hạn', nowHour - 3, 1); // Ended two hours ago.
    final mock = MockLockTransport();
    await tester.pumpWidget(_app(mock, guests: book));
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();

    final button = find.widgetWithText(OutlinedButton, 'Thử khách mở khóa');
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    expect(
      find.text('Hãy tạo một mã PIN còn hạn để thử khách mở khóa.'),
      findsOneWidget,
    );

    // A PIN valid now enables it, even though an invalid one is newer.
    await issue('Đang ở', nowHour, 24);
    await issue('Tuần sau', nowHour + 168, 24);
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('Đang ở · '), findsOneWidget);
  });
}
