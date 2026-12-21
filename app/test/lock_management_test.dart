// Khóa tab: several paired locks, choose the one in use, rename, unpair one.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

const _lockA = '24:6F:28:A1:B2:C3'; // SmartLock-B2C3, passkey 482915
const _lockB = '24:6F:28:C4:D5:E6'; // SmartLock-D5E6, passkey 275064

OwnerApp _app(MockLockTransport mock, SecretStore secrets) {
  final kPin = deriveKPin(
    MockLockTransport.demoMasterSeed,
    MockLockTransport.demoDeviceId,
  );
  return OwnerApp(
    transport: mock,
    pinEngine: OfflinePinEngine(kPin: kPin),
    deviceId: MockLockTransport.demoDeviceId,
    keys: MockLockTransport.demoKeys,
    guestBook: GuestBook(kPin: kPin, storage: MemoryGuestStorage()),
    credentialStore: CredentialStore(secrets),
    clock: () => DateTime.utc(2026, 12, 9, 7, 25),
  );
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder _guest(String name) => find.descendant(
  of: find.byKey(const ValueKey('guest-book')),
  matching: find.textContaining('$name · '),
);

String _chip(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('lock-chip'))).data!;

Future<void> _tap(WidgetTester tester, Finder f) async {
  // Lazily built lists: scroll until the widget exists.
  if (f.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      f,
      200,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _pair(WidgetTester tester, String lockId, String passkey) async {
  await _tap(tester, find.byKey(const ValueKey('scan-locks')));
  await _tap(tester, find.byKey(ValueKey('lock-$lockId')));
  final submit = find.byKey(const ValueKey('pair-submit'));
  if (submit.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      submit,
      200,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(submit);
  await tester.pumpAndSettle();
  await tester.tap(submit);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.enterText(find.byKey(const ValueKey('os-passkey')), passkey);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('os-pair-ok')));
  await tester.pumpAndSettle();
  // Let the success toast go away.
  await tester.pumpAndSettle(const Duration(seconds: 5));
}

Future<void> _issuePin(WidgetTester tester, String guest) async {
  await tester.tap(find.byIcon(Icons.dialpad_rounded));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const ValueKey('guest-name')), guest);
  await _tap(tester, find.byIcon(Icons.password_rounded));
  await tester.pumpAndSettle(const Duration(seconds: 5));
}

Future<void> _openLocks(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.bluetooth_rounded));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('two locks: the newest is in use, tap another to switch, '
      'rename, unpair one and keep the other', (tester) async {
    _phone(tester);
    final mock = MockLockTransport();
    final secrets = MemorySecretStore();
    final store = CredentialStore(secrets);
    await tester.pumpWidget(_app(mock, secrets));
    await tester.pumpAndSettle();
    await _openLocks(tester);
    expect(find.text('Ghép đôi khóa'), findsOneWidget);

    await _pair(tester, _lockA, '482915');
    expect(find.text('Khóa của bạn'), findsOneWidget);
    expect(find.text('Ghép thêm khóa'), findsOneWidget);
    // One lock: the chip needs no name.
    expect(_chip(tester), 'Đã ghép đôi');

    // The lock already paired here is not offered again.
    await _tap(tester, find.byKey(const ValueKey('scan-locks')));
    expect(find.text('Đã ghép với điện thoại này'), findsOneWidget);

    await _pair(tester, _lockB, '275064');
    expect(find.byKey(const ValueKey('paired-28A1B2C3')), findsOneWidget);
    expect(find.byKey(const ValueKey('paired-28C4D5E6')), findsOneWidget);
    expect(_chip(tester), 'SmartLock-D5E6');
    expect(await store.activeDeviceId(), 0x28C4D5E6);

    // A PIN for lock B stays with lock B.
    await _issuePin(tester, 'Khách B');
    expect(_guest('Khách B'), findsOneWidget);

    await _openLocks(tester);
    await _tap(tester, find.byKey(const ValueKey('paired-28A1B2C3')));
    expect(_chip(tester), 'SmartLock-B2C3');
    expect(await store.activeDeviceId(), 0x28A1B2C3);

    await tester.tap(find.byIcon(Icons.dialpad_rounded));
    await tester.pumpAndSettle();
    expect(_guest('Khách B'), findsNothing);

    // Rename lock A.
    await _openLocks(tester);
    await _tap(tester, find.byKey(const ValueKey('rename-28A1B2C3')));
    expect(find.byKey(const ValueKey('rename-dialog')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('rename-field')), '   ');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('rename-save')))
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('rename-field')),
      ' Phòng 201 ',
    );
    await tester.pump();
    await _tap(tester, find.byKey(const ValueKey('rename-save')));
    expect(_chip(tester), 'Phòng 201');
    expect((await store.pairedLocks()).map((l) => l.name), [
      'Phòng 201',
      'SmartLock-D5E6',
    ]);
    await tester.pumpAndSettle(const Duration(seconds: 5));

    // Unpair lock B, which is not the one in use.
    await _tap(tester, find.byKey(const ValueKey('unpair-28C4D5E6')));
    expect(find.text('Huỷ ghép đôi SmartLock-D5E6?'), findsOneWidget);
    await _tap(tester, find.byKey(const ValueKey('unpair-confirm')));
    expect(find.byKey(const ValueKey('paired-28C4D5E6')), findsNothing);
    expect(find.byKey(const ValueKey('paired-28A1B2C3')), findsOneWidget);
    expect(_chip(tester), 'Đã ghép đôi');
    expect(await store.activeDeviceId(), 0x28A1B2C3);
    final scan = await mock.scanLocks();
    expect(scan.firstWhere((l) => l.id == _lockB).inSetupMode, isTrue);
    expect(scan.firstWhere((l) => l.id == _lockA).inSetupMode, isFalse);

    // Lock A still answers with its own keys.
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const ValueKey('sync')));
    expect(find.textContaining('Chưa cập nhật được'), findsNothing);
    expect(find.textContaining('không có dấu hiệu bị sửa'), findsOneWidget);

    // Unpairing the last lock goes back to demo mode.
    await _openLocks(tester);
    await _tap(tester, find.byKey(const ValueKey('unpair-28A1B2C3')));
    await _tap(tester, find.byKey(const ValueKey('unpair-confirm')));
    expect(_chip(tester), 'Chế độ demo');
    expect(find.text('Ghép đôi khóa'), findsOneWidget);
    expect(await store.pairedLocks(), isEmpty);
  });

  testWidgets('cancelling the rename dialog keeps the name', (tester) async {
    _phone(tester);
    final mock = MockLockTransport();
    final secrets = MemorySecretStore();
    await tester.pumpWidget(_app(mock, secrets));
    await tester.pumpAndSettle();
    await _openLocks(tester);
    await _pair(tester, _lockA, '482915');
    await _tap(tester, find.byKey(const ValueKey('rename-28A1B2C3')));
    await tester.enterText(find.byKey(const ValueKey('rename-field')), 'X');
    await _tap(tester, find.byKey(const ValueKey('rename-cancel')));
    expect(
      (await CredentialStore(secrets).pairedLocks()).single.name,
      'SmartLock-B2C3',
    );
  });

  group('Điều khiển khóa', () {
    testWidgets('hidden until a lock is paired', (tester) async {
      _phone(tester);
      await tester.pumpWidget(_app(MockLockTransport(), MemorySecretStore()));
      await tester.pumpAndSettle();
      await _openLocks(tester);
      expect(find.byKey(const ValueKey('lock-controls')), findsNothing);
    });

    testWidgets('Mở khóa asks first; cancel sends nothing; a stuck motor is '
        'explained', (tester) async {
      _phone(tester);
      final mock = MockLockTransport();
      await tester.pumpWidget(_app(mock, MemorySecretStore()));
      await tester.pumpAndSettle();
      await _openLocks(tester);
      await _pair(tester, _lockA, '482915');
      expect(find.text('Điều khiển SmartLock-B2C3'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('unlock')));
      expect(find.text('Mở SmartLock-B2C3?'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('unlock-cancel')));
      expect(mock.unlockCount, 0);

      await _tap(tester, find.byKey(const ValueKey('unlock')));
      await _tap(tester, find.byKey(const ValueKey('unlock-confirm')));
      expect(mock.unlockCount, 1);
      expect(find.text('Đã mở SmartLock-B2C3.'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));

      mock.motorJammed = true;
      await _tap(tester, find.byKey(const ValueKey('unlock')));
      await _tap(tester, find.byKey(const ValueKey('unlock-confirm')));
      expect(mock.unlockCount, 1);
      expect(find.textContaining('Chốt cửa bị kẹt'), findsOneWidget);
      expect(find.textContaining('MOTOR'), findsNothing);
    });

    testWidgets('Đổi PIN chủ needs the same 6 digits twice, then sends '
        'them', (tester) async {
      _phone(tester);
      final mock = MockLockTransport();
      await tester.pumpWidget(_app(mock, MemorySecretStore()));
      await tester.pumpAndSettle();
      await _openLocks(tester);
      await _pair(tester, _lockA, '482915');

      final save = find.byKey(const ValueKey('master-pin-save'));
      bool saveEnabled() => tester.widget<FilledButton>(save).onPressed != null;

      await _tap(tester, find.byKey(const ValueKey('change-master-pin')));
      expect(find.text('Đổi PIN chủ?'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-new')),
        '65432',
      );
      await tester.pump();
      expect(saveEnabled(), isFalse);
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-new')),
        '654321',
      );
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-repeat')),
        '654320',
      );
      await tester.pump();
      expect(find.text('Hai lần nhập chưa giống nhau'), findsOneWidget);
      expect(saveEnabled(), isFalse);

      // Cancel: nothing is sent.
      await _tap(tester, find.byKey(const ValueKey('master-pin-cancel')));
      expect(mock.masterPin, isNull);

      await _tap(tester, find.byKey(const ValueKey('change-master-pin')));
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-new')),
        '654321',
      );
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-repeat')),
        '654321',
      );
      await tester.pump();
      expect(saveEnabled(), isTrue);
      await _tap(tester, save);
      expect(mock.masterPin, '654321');
      expect(find.text('Đã đổi PIN chủ của SmartLock-B2C3.'), findsOneWidget);
      // The PIN is not shown anywhere once sent.
      expect(find.textContaining('654321'), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 5));

      mock.masterPinStorageFails = true;
      await _tap(tester, find.byKey(const ValueKey('change-master-pin')));
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-new')),
        '111111',
      );
      await tester.enterText(
        find.byKey(const ValueKey('master-pin-repeat')),
        '111111',
      );
      await tester.pump();
      await _tap(tester, save);
      expect(mock.masterPin, '654321');
      expect(find.textContaining('PIN chủ cũ vẫn dùng được'), findsOneWidget);
    });
  });
}
