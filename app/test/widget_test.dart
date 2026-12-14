import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

void main() {
  testWidgets('preview a sample PIN, browse both pages and return', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(OwnerApp(transport: MockLockTransport()));
    await tester.pumpAndSettle();
    expect(find.text('Mô phỏng'), findsOneWidget);
    await tester.tap(find.text('Xem PIN mẫu'));
    await tester.pumpAndSettle();
    expect(find.text('012 345 678'), findsOneWidget);
    await tester.tap(find.text('Một lần'));
    await tester.pumpAndSettle();
    expect(find.text('012 345 678'), findsNothing);

    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Nhập sai PIN'), findsOneWidget);
    expect(find.text('1–6 / 8'), findsOneWidget);
    expect(find.text('Đã xác minh'), findsOneWidget);
    final next = find.byTooltip('Trang sau');
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('7–8 / 8'), findsOneWidget);
    expect(find.text('Nhập sai PIN'), findsNothing);
    await tester.tap(find.byTooltip('Trang trước'));
    await tester.pumpAndSettle();
    expect(find.text('1–6 / 8'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.dialpad_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Xem PIN mẫu'));
    await tester.pumpAndSettle();
    expect(find.text('123 456 789'), findsOneWidget);
  });

  testWidgets('empty mock shows no paging controls', (tester) async {
    await tester.pumpWidget(
      OwnerApp(transport: MockLockTransport(eventCount: 0)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Chưa có sự kiện.'), findsOneWidget);
    expect(find.byTooltip('Trang sau'), findsNothing);
  });

  testWidgets('demo tamper turns the banner red, marks the record, restores', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(OwnerApp(transport: MockLockTransport()));
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Đã xác minh'), findsOneWidget);
    expect(find.text('8 bản ghi · chuỗi hash nguyên vẹn'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);

    await tester.tap(find.text('Giả lập log bị sửa'));
    await tester.pumpAndSettle();
    expect(find.text('Đã xác minh'), findsNothing);
    expect(find.text('Nhật ký đã bị sửa'), findsOneWidget);
    expect(find.text('1 bản ghi sai chuỗi hash'), findsOneWidget);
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

    await tester.tap(find.text('Khôi phục log gốc'));
    await tester.pumpAndSettle();
    expect(find.text('Đã xác minh'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.text('Nhập sai PIN'), findsOneWidget);
    expect(find.text('Giả lập log bị sửa'), findsOneWidget);
  });

  testWidgets('opens the page holding the first broken record', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final mock = MockLockTransport(eventCount: 50)..tamperRecord(20, 3);
    await tester.pumpWidget(OwnerApp(transport: mock));
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Nhật ký đã bị sửa'), findsOneWidget);
    expect(find.text('19–24 / 50'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('log-20')),
        matching: find.byIcon(Icons.warning_amber_rounded),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Sai chuỗi hash'), findsOneWidget);
  });
}
