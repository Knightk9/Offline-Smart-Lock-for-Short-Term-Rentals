import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/transport/flutter_blue_lock_transport.dart';
import 'package:smart_lock_owner/app_setup.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/demo_mode.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/screens/log_screen.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/ble_unavailable_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

final _kPin = deriveKPin(
  MockLockTransport.demoMasterSeed,
  MockLockTransport.demoDeviceId,
);

/// Runs [body] as the default build (no `--dart-define=DEMO=true`).
void _withoutDemo() {
  setUp(() => DemoMode.enabled = false);
  tearDown(() => DemoMode.enabled = true);
}

void _tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openLogs(WidgetTester tester) async {
  _tallView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LogScreen(
          transport: MockLockTransport(),
          keys: MockLockTransport.demoKeys,
          guestBook: GuestBook(kPin: _kPin, storage: MemoryGuestStorage()),
          clock: () => DateTime.utc(2026, 12, 9, 7, 25),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const _demoButtons = [
  'Thử khách mở khóa',
  'Thử sửa nhật ký',
  'Thử tháo pin đồng hồ',
];

void main() {
  test('the flag is off unless the build passes DEMO=true', () {
    // `flutter test` runs without --dart-define; tests turn it on in code.
    expect(DemoMode.fromEnvironment, isFalse);
    expect(DemoMode.enabled, isTrue); // test/flutter_test_config.dart
  });

  group('DEMO build', () {
    testWidgets('Nhật ký shows the demo buttons for the mock lock', (
      tester,
    ) async {
      await _openLogs(tester);
      for (final label in _demoButtons) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('unpaired: Tạo PIN still makes demo-seed PINs', (tester) async {
      _tallView(tester);
      await tester.pumpWidget(
        OwnerApp(
          transport: MockLockTransport(),
          pinEngine: OfflinePinEngine(kPin: _kPin),
          deviceId: MockLockTransport.demoDeviceId,
          guestBook: GuestBook(kPin: _kPin, storage: MemoryGuestStorage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Cần ghép đôi với khóa trước'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('guest-name')), 'An');
      await tester.tap(find.byKey(const ValueKey('generate-pin')));
      await tester.pumpAndSettle();
      expect(find.text('Chưa tạo PIN'), findsNothing);
    });

    test('unpaired app runs on the mock lock', () async {
      final setup = await loadAppSetup(
        secrets: MemorySecretStore(),
        guestFile: MemoryGuestStorage(),
      );
      expect(setup.transport, isA<MockLockTransport>());
    });
  });

  group('default build (no DEMO flag)', () {
    _withoutDemo();

    testWidgets('Nhật ký hides every demo button', (tester) async {
      await _openLogs(tester);
      for (final label in _demoButtons) {
        expect(find.text(label), findsNothing, reason: label);
      }
      expect(find.text('Khôi phục nhật ký gốc'), findsNothing);
    });

    test('unpaired app never picks the mock lock', () async {
      final setup = await loadAppSetup(
        secrets: MemorySecretStore(),
        guestFile: MemoryGuestStorage(),
      );
      expect(setup.transport, isA<FlutterBlueLockTransport>());
    });

    test('a saved mock pairing does not bring the mock lock back', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets).savePairing(
        LockCredentials(
          deviceId: MockLockTransport.demoDeviceId,
          masterSeed: Uint8List(32),
          simulated: true,
        ),
      );
      final setup = await loadAppSetup(
        secrets: secrets,
        guestFile: MemoryGuestStorage(),
      );
      expect(setup.transport, isA<FlutterBlueLockTransport>());
    });

    OwnerApp app({required bool simulation}) => OwnerApp(
      transport: const BleUnavailableTransport(),
      pinEngine: OfflinePinEngine(kPin: _kPin),
      deviceId: MockLockTransport.demoDeviceId,
      guestBook: GuestBook(kPin: _kPin, storage: MemoryGuestStorage()),
      simulation: simulation,
    );

    testWidgets('unpaired: Nhật ký asks to pair first, not to stand near '
        'the lock, and its button opens Ghép đôi', (tester) async {
      await tester.pumpWidget(app(simulation: true));
      await tester.tap(find.text('Nhật ký'));
      await tester.pumpAndSettle();
      expect(find.text('Cần ghép đôi với khóa trước'), findsOneWidget);
      expect(find.textContaining('đứng gần khóa'), findsNothing);
      expect(find.text('Không tải được nhật ký.'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('log-open-pairing')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        2,
      );
    });

    testWidgets('paired but unreachable: the usual load error, no pairing '
        'card', (tester) async {
      await tester.pumpWidget(app(simulation: false));
      await tester.tap(find.text('Nhật ký'));
      await tester.pumpAndSettle();
      expect(find.text('Cần ghép đôi với khóa trước'), findsNothing);
      expect(find.text('Không tải được nhật ký.'), findsOneWidget);
    });

    testWidgets('unpaired: Tạo PIN asks to pair first, its button is '
        'disabled and no PIN is made from the demo seed', (tester) async {
      _tallView(tester);
      final book = GuestBook(kPin: _kPin, storage: MemoryGuestStorage());
      await tester.pumpWidget(
        OwnerApp(
          transport: const BleUnavailableTransport(),
          pinEngine: OfflinePinEngine(kPin: _kPin),
          deviceId: MockLockTransport.demoDeviceId,
          guestBook: book,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Cần ghép đôi với khóa trước'), findsOneWidget);
      final button = find.byKey(const ValueKey('generate-pin'));
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('guest-name')), 'An');
      await tester.tap(button, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Chưa tạo PIN'), findsOneWidget);
      expect(book.pins, isEmpty);

      await tester.tap(find.byKey(const ValueKey('pin-open-pairing')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        2,
      );
    });

    testWidgets('paired: Tạo PIN works as usual', (tester) async {
      _tallView(tester);
      await tester.pumpWidget(app(simulation: false));
      await tester.pumpAndSettle();
      expect(find.text('Cần ghép đôi với khóa trước'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('guest-name')), 'An');
      await tester.tap(find.byKey(const ValueKey('generate-pin')));
      await tester.pumpAndSettle();
      expect(find.text('Chưa tạo PIN'), findsNothing);
    });

    testWidgets('the app bar says "Chưa ghép đôi", not "Chế độ demo"', (
      tester,
    ) async {
      await tester.pumpWidget(
        OwnerApp(
          transport: const BleUnavailableTransport(),
          pinEngine: OfflinePinEngine(kPin: _kPin),
          deviceId: MockLockTransport.demoDeviceId,
          guestBook: GuestBook(kPin: _kPin, storage: MemoryGuestStorage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chưa ghép đôi'), findsOneWidget);
      expect(find.text('Chế độ demo'), findsNothing);
    });
  });
}
