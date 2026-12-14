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
}
