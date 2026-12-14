import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/app_setup.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/pairing/pairing_service.dart';
import 'package:smart_lock_owner/screens/pairing_screen.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/ble_unavailable_transport.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

String _toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

final _fixedSeed = Uint8List.fromList(List.generate(32, (i) => 0xA0 + i));
const _fixedDeviceId = 0x28A1B2C3;

List<String> _secretForms(Uint8List secret) => [
  _toHex(secret),
  _toHex(secret).toUpperCase(),
  base64Encode(secret),
  secret.join(', '),
];

/// Secure storage that rejects every write (e.g. locked keyring / Keystore).
final class _FailingWriteSecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async =>
      throw StateError('secure storage write failed');

  @override
  Future<void> delete(String key) async {}
}

MockLockTransport _mockWithFixedSeed({
  Duration latency = Duration.zero,
  bool failScan = false,
}) => MockLockTransport(
  latency: latency,
  failScan: failScan,
  scanDevices: [
    MockLockDevice(
      id: '24:6F:28:A1:B2:C3',
      name: 'SmartLock-B2C3',
      deviceId: _fixedDeviceId,
      oledPasskey: '482915',
      state: LockAdvertisingState.unprovisionedSetup,
      rssi: -48,
      fixedSeed: _fixedSeed,
    ),
    MockLockDevice(
      id: '24:6F:28:DE:AD:02',
      name: 'SmartLock-AD02',
      deviceId: 0x28DEAD02,
      oledPasskey: '193847',
      state: LockAdvertisingState.provisionedNormal,
      rssi: -68,
    ),
  ],
);

OwnerApp _buildApp({
  required LockTransport transport,
  required SecretStore secrets,
  GuestStorage? guestStorage,
}) {
  final kPin = deriveKPin(
    MockLockTransport.demoMasterSeed,
    MockLockTransport.demoDeviceId,
  );
  return OwnerApp(
    transport: transport,
    pinEngine: OfflinePinEngine(kPin: kPin),
    deviceId: MockLockTransport.demoDeviceId,
    guestBook: GuestBook(
      kPin: kPin,
      storage: guestStorage ?? MemoryGuestStorage(),
    ),
    credentialStore: CredentialStore(secrets),
    clock: () => DateTime.utc(2026, 12, 9, 7, 25),
  );
}

/// Guest storage whose reads wait until [release] is called.
final class _GatedGuestStorage implements GuestStorage {
  _GatedGuestStorage(this.data);
  String? data;
  final _gate = Completer<void>();
  int reads = 0;

  void release() => _gate.complete();

  @override
  Future<String?> read() async {
    reads++;
    await _gate.future;
    return data;
  }

  @override
  Future<void> write(String data) async => this.data = data;
}

/// Pairs the SETUP-mode mock lock from the Pairing tab, using its OLED
/// passkey.
Future<void> _pairViaUi(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.bluetooth_rounded));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('scan-locks')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('lock-24:6F:28:A1:B2:C3')));
  await tester.pumpAndSettle();
  final scrollable = find
      .descendant(
        of: find.byType(PairingScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  final field = find.byKey(const ValueKey('pairing-passkey'));
  await tester.scrollUntilVisible(field, 100, scrollable: scrollable);
  await tester.enterText(field, '482915');
  final submit = find.byKey(const ValueKey('pair-submit'));
  await tester.scrollUntilVisible(submit, 100, scrollable: scrollable);
  await tester.tap(submit);
}

Future<void> _issuePinInUi(WidgetTester tester, String guest) async {
  await tester.tap(find.byIcon(Icons.dialpad_rounded));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const ValueKey('guest-name')), guest);
  final gen = find.byIcon(Icons.password_rounded);
  await tester.scrollUntilVisible(
    gen,
    100,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(gen);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('after pairing, the app switches only once the guest book '
      'has loaded; nothing issued afterwards is lost', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final kPin = deriveKPin(
      MockLockTransport.demoMasterSeed,
      MockLockTransport.demoDeviceId,
    );
    final saved = MemoryGuestStorage();
    await GuestBook(kPin: kPin, storage: saved).add(
      guestName: 'Khách Cũ',
      pin: '956481967',
      type: PinType.duration,
      startHourUtc: 499111,
      durationHours: 24,
      issuedAt: DateTime.utc(2026, 12, 9, 7),
    );
    final storage = _GatedGuestStorage(saved.data);
    await tester.pumpWidget(
      _buildApp(
        transport: _mockWithFixedSeed(),
        secrets: MemorySecretStore(),
        guestStorage: storage,
      ),
    );
    await tester.pumpAndSettle();

    await _pairViaUi(tester);
    await tester.pumpAndSettle();
    expect(storage.reads, 1); // The paired book is loading...
    expect(find.text('Ghép đôi thành công'), findsOneWidget);
    expect(find.text('Mô phỏng'), findsOneWidget); // ...so no switch yet.

    storage.release();
    await tester.pumpAndSettle();
    expect(find.text('Đã ghép đôi'), findsOneWidget);

    await tester.pumpAndSettle(const Duration(seconds: 5));
    await _issuePinInUi(tester, 'Khách Mới');
    final names = (jsonDecode(storage.data!) as List)
        .map((e) => (e as Map)['guest'])
        .toList();
    expect(names, ['Khách Cũ', 'Khách Mới']);
  });

  group('ProvisionSeed (RESP_PROVISION_SEED 0x81)', () {
    test('parses 52-byte payload in little-endian and redacts secrets', () {
      final nonce = Uint8List.fromList(List.generate(16, (i) => 0x50 + i));
      final payload = Uint8List(52)
        ..setRange(0, 32, _fixedSeed)
        ..setRange(32, 48, nonce);
      ByteData.sublistView(payload).setUint32(48, 0x12345678, Endian.little);

      final parsed = ProvisionSeed.fromPayload(payload);
      expect(parsed.masterSeed, _fixedSeed);
      expect(parsed.confirmNonce, nonce);
      expect(parsed.deviceId, 0x12345678);
      expect(parsed.deviceIdHex, '12345678');

      // Mutating returned copies does not alter the parsed seed.
      parsed.masterSeed[0] ^= 0xFF;
      expect(parsed.masterSeed, _fixedSeed);

      final text = '$parsed';
      expect(text, contains('12345678'));
      expect(text, contains('<redacted>'));
      for (final form in [
        ..._secretForms(_fixedSeed),
        ..._secretForms(nonce),
      ]) {
        expect(text, isNot(contains(form)));
      }
    });

    test('rejects invalid payload lengths', () {
      for (final len in [0, 32, 51, 53, 64]) {
        expect(
          () => ProvisionSeed.fromPayload(Uint8List(len)),
          throwsFormatException,
          reason: 'length $len',
        );
      }
    });
  });

  group('PairingService + MockLockTransport', () {
    test(
      'scans, verifies 6-digit passkey, receives seed and persists',
      () async {
        final transport = _mockWithFixedSeed();
        final secrets = MemorySecretStore();
        final store = CredentialStore(secrets);
        final service = PairingService(
          transport: transport,
          credentialStore: store,
        );

        final locks = await service.scanLocks();
        expect(locks, hasLength(2));
        expect(locks.first.inSetupMode, isTrue);
        expect(locks.last.inSetupMode, isFalse);

        final result = await service.pairLock(
          lock: locks.first,
          passkey: '482915',
        );
        expect(result.deviceId, _fixedDeviceId);
        expect(result.deviceIdHex, '28A1B2C3');
        for (final form in _secretForms(_fixedSeed)) {
          expect('$result', isNot(contains(form)));
        }

        // Saved in secure storage and loads cleanly on next startup.
        final stored = await store.load();
        expect(stored, isNotNull);
        expect(stored!.deviceId, _fixedDeviceId);
        expect(stored.masterSeed, _fixedSeed);

        final setup = await loadAppSetup(
          secrets: secrets,
          guestFile: MemoryGuestStorage(),
        );
        expect(setup.simulation, isFalse);
        expect(setup.deviceId, _fixedDeviceId);

        // Lock transitioned out of SETUP mode after pairing committed.
        final rescan = await service.scanLocks();
        expect(rescan.first.inSetupMode, isFalse);
      },
    );

    test(
      'rejects wrong or malformed passkey without saving anything',
      () async {
        final transport = _mockWithFixedSeed();
        final secrets = MemorySecretStore();
        final store = CredentialStore(secrets);
        final service = PairingService(
          transport: transport,
          credentialStore: store,
        );
        final lock = (await service.scanLocks()).first;

        for (final bad in ['', '12345', '1234567', 'abcdef', '000000']) {
          await expectLater(
            service.pairLock(lock: lock, passkey: bad),
            throwsA(
              isA<ProvisioningException>().having(
                (e) => e.failure,
                'failure',
                ProvisioningFailure.invalidPasskey,
              ),
            ),
            reason: 'passkey "$bad"',
          );
        }
        expect(await store.load(), isNull);
      },
    );

    test(
      'rejects lock not in SETUP mode with ERR_INVALID_STATE (0x05)',
      () async {
        final transport = _mockWithFixedSeed();
        final secrets = MemorySecretStore();
        final service = PairingService(
          transport: transport,
          credentialStore: CredentialStore(secrets),
        );
        final alreadyPaired = (await service.scanLocks()).last;

        await expectLater(
          service.pairLock(lock: alreadyPaired, passkey: '193847'),
          throwsA(
            isA<ProvisioningException>()
                .having(
                  (e) => e.failure,
                  'failure',
                  ProvisioningFailure.invalidState,
                )
                .having(
                  (e) => e.protocolErrorCode,
                  'protocolErrorCode',
                  BleErrorCode.invalidState,
                ),
          ),
        );
        expect(await CredentialStore(secrets).load(), isNull);
      },
    );

    test('reports storage failure and keeps lock pairable for retry', () async {
      final transport = _mockWithFixedSeed();
      final service = PairingService(
        transport: transport,
        credentialStore: CredentialStore(_FailingWriteSecretStore()),
      );
      final lock = (await service.scanLocks()).first;

      await expectLater(
        service.pairLock(lock: lock, passkey: '482915'),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.storageFailed,
          ),
        ),
      );
      // Lock stayed in SETUP mode because save failed.
      expect((await transport.scanLocks()).first.inSetupMode, isTrue);
    });

    test('maps BleUnavailableTransport to unsupported failure', () async {
      final service = PairingService(
        transport: const BleUnavailableTransport(),
        credentialStore: CredentialStore(MemorySecretStore()),
      );
      await expectLater(
        service.scanLocks(),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.unsupported,
          ),
        ),
      );
    });
  });

  group('PairingScreen widget flow', () {
    testWidgets(
      'scan, fail on wrong passkey, succeed on OLED passkey, save seed, update app',
      (tester) async {
        tester.view.physicalSize = const Size(360, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final transport = _mockWithFixedSeed();
        final secrets = MemorySecretStore();
        await tester.pumpWidget(
          _buildApp(transport: transport, secrets: secrets),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mô phỏng'), findsOneWidget);

        // Open Pairing tab.
        await tester.tap(find.byIcon(Icons.bluetooth_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Ghép đôi khóa'), findsOneWidget);
        expect(find.text('Chưa kết nối khóa'), findsOneWidget);

        // Scan locks.
        await tester.tap(find.byKey(const ValueKey('scan-locks')));
        await tester.pumpAndSettle();
        expect(find.text('SmartLock-B2C3'), findsOneWidget);
        expect(find.text('SmartLock-AD02'), findsOneWidget);

        // Tapping an already-provisioned lock refuses selection.
        await tester.tap(find.byKey(const ValueKey('lock-24:6F:28:DE:AD:02')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('pairing-passkey')), findsNothing);

        // Select the SETUP-mode lock.
        await tester.tap(find.byKey(const ValueKey('lock-24:6F:28:A1:B2:C3')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('mock-oled-passkey')), findsOneWidget);
        expect(find.textContaining('482 915'), findsOneWidget);

        Future<void> submitPasskey(String code) async {
          final scrollable = find
              .descendant(
                of: find.byType(PairingScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          final field = find.byKey(const ValueKey('pairing-passkey'));
          await tester.scrollUntilVisible(field, 100, scrollable: scrollable);
          await tester.enterText(field, code);
          final submit = find.byKey(const ValueKey('pair-submit'));
          await tester.scrollUntilVisible(submit, 100, scrollable: scrollable);
          await tester.tap(submit);
          await tester.pumpAndSettle();
        }

        // Enter wrong 6-digit passkey -> failure banner, nothing saved.
        await submitPasskey('111111');
        expect(find.text('Ghép đôi thất bại'), findsOneWidget);
        expect(
          find.textContaining('Sai passkey 6 số'),
          findsAtLeastNWidgets(1),
        );
        expect(await CredentialStore(secrets).load(), isNull);
        expect(find.text('Mô phỏng'), findsOneWidget);

        // Enter the correct OLED passkey -> success banner, seed saved, app updated.
        await submitPasskey('482915');
        expect(find.text('Ghép đôi thành công'), findsOneWidget);
        expect(find.textContaining('0x28A1B2C3'), findsOneWidget);
        expect(find.text('Đã ghép đôi'), findsOneWidget);
        expect(find.text('Mô phỏng'), findsNothing);

        // Verify seed is saved in secure storage and NEVER shown in UI.
        final saved = await CredentialStore(secrets).load();
        expect(saved!.deviceId, _fixedDeviceId);
        expect(saved.masterSeed, _fixedSeed);

        final allText = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
            .join('\n');
        for (final form in _secretForms(_fixedSeed)) {
          expect(allText, isNot(contains(form)));
        }

        // Switching to Tạo PIN generates PINs using the newly paired seed.
        await tester.pumpAndSettle(const Duration(seconds: 5));
        await tester.tap(find.byIcon(Icons.dialpad_rounded));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('guest-name')),
          'Khách Mới',
        );
        final genButton = find.byIcon(Icons.password_rounded);
        await tester.scrollUntilVisible(
          genButton,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(genButton);
        await tester.pumpAndSettle();
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 1000));
        await tester.pumpAndSettle();

        final expectedPin =
            OfflinePinEngine(kPin: deriveKPin(_fixedSeed, _fixedDeviceId))
                .generateOfflinePin(
                  deviceId: _fixedDeviceId,
                  startHourUtc: 499111,
                  durationHours: 24,
                  type: PinType.duration,
                );
        final grouped =
            '${expectedPin.substring(0, 3)} '
            '${expectedPin.substring(3, 6)} '
            '${expectedPin.substring(6)}';
        expect(find.text(grouped), findsOneWidget);
        expect(find.text('956 481 967'), findsNothing); // Not the demo seed.
      },
    );

    testWidgets('shows failure banner when secure storage write fails', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _buildApp(
          transport: _mockWithFixedSeed(),
          secrets: _FailingWriteSecretStore(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.bluetooth_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('scan-locks')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('lock-24:6F:28:A1:B2:C3')));
      await tester.pumpAndSettle();
      final scrollable = find
          .descendant(
            of: find.byType(PairingScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      final field = find.byKey(const ValueKey('pairing-passkey'));
      await tester.scrollUntilVisible(field, 100, scrollable: scrollable);
      await tester.enterText(field, '482915');
      final submit = find.byKey(const ValueKey('pair-submit'));
      await tester.scrollUntilVisible(submit, 100, scrollable: scrollable);
      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(find.text('Ghép đôi thất bại'), findsOneWidget);
      expect(
        find.textContaining('Không lưu được khóa chủ vào bộ nhớ an toàn'),
        findsAtLeastNWidgets(1),
      );
      expect(find.text('Mô phỏng'), findsOneWidget);
    });

    testWidgets('shows failure banner when scanning fails', (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _buildApp(
          transport: _mockWithFixedSeed(failScan: true),
          secrets: MemorySecretStore(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.bluetooth_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('scan-locks')));
      await tester.pumpAndSettle();

      expect(find.text('Quét khóa thất bại'), findsOneWidget);
    });
  });
}
