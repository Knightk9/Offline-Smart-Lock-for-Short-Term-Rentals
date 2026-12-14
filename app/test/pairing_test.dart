import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/app_setup.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/pairing/pairing_service.dart';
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

/// Delegates to a mock lock but lets a test watch or replace the
/// `CMD_PROVISION_CONFIRM` exchange.
final class _ConfirmSpy implements LockTransport {
  _ConfirmSpy(this.inner, {this.onConfirm, this.rewriteReply});
  final MockLockTransport inner;
  final Future<void> Function(Uint8List frame)? onConfirm;
  final Uint8List Function(Uint8List reply)? rewriteReply;
  ProvisionSeed? lastSeed;

  @override
  Future<LockHello> hello() => inner.hello();
  @override
  Future<LogPage> getLogs(int startIdx, int maxCount) =>
      inner.getLogs(startIdx, maxCount);
  @override
  Future<List<DiscoveredLock>> scanLocks() => inner.scanLocks();
  @override
  Future<void> bond(String lockId) => inner.bond(lockId);
  @override
  Future<ProvisionSeed> provisionInit(String lockId) async =>
      lastSeed = await inner.provisionInit(lockId);
  @override
  Future<Uint8List> unpair(Uint8List frame) => inner.unpair(frame);
  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) async {
    await onConfirm?.call(frame);
    final reply = await inner.provisionConfirm(lockId, frame);
    return rewriteReply?.call(reply) ?? reply;
  }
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
  final submit = find.byKey(const ValueKey('pair-submit'));
  await tester.ensureVisible(submit);
  await tester.pumpAndSettle();
  await tester.tap(submit);
  await _answerOsDialog(tester, '482915');
}

/// Types [code] into the simulated OS pairing dialog (null = cancel).
Future<void> _answerOsDialog(WidgetTester tester, String? code) async {
  // The pair button spins while the dialog is open, so don't wait to settle.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  expect(find.byKey(const ValueKey('os-pairing-dialog')), findsOneWidget);
  if (code == null) {
    await tester.tap(find.byKey(const ValueKey('os-pair-cancel')));
    return;
  }
  await tester.enterText(find.byKey(const ValueKey('os-passkey')), code);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('os-pair-ok')));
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
    expect(find.text('Chế độ demo'), findsOneWidget); // ...so no switch yet.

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
      'scans, bonds, sends empty PROVISION_INIT, receives seed and persists',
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

        final result = await service.pairLock(lock: locks.first);
        expect(transport.isBonded(locks.first.id), isTrue);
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

    test('a wrong passkey in the OS dialog fails bonding; nothing is sent '
        'or saved', () async {
      final transport = _mockWithFixedSeed();
      final store = CredentialStore(MemorySecretStore());
      final service = PairingService(
        transport: transport,
        credentialStore: store,
      );
      final lock = (await service.scanLocks()).first;
      final prompts = <String>[];
      transport.bondingPrompt = (name) async {
        prompts.add(name);
        return '111111';
      };

      await expectLater(
        service.pairLock(lock: lock),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.bondingFailed,
          ),
        ),
      );
      expect(prompts, ['SmartLock-B2C3']);
      expect(transport.isBonded(lock.id), isFalse);
      expect(await store.load(), isNull);
      expect((await transport.scanLocks()).first.inSetupMode, isTrue);
    });

    test('cancelling the OS dialog reports bondingCancelled', () async {
      final transport = _mockWithFixedSeed()..bondingPrompt = (_) async => null;
      final store = CredentialStore(MemorySecretStore());
      final service = PairingService(
        transport: transport,
        credentialStore: store,
      );
      final lock = (await service.scanLocks()).first;
      await expectLater(
        service.pairLock(lock: lock),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.bondingCancelled,
          ),
        ),
      );
      expect(await store.load(), isNull);
    });

    test('PROVISION_INIT carries no passkey and needs a bonded link', () async {
      final transport = _mockWithFixedSeed();
      const lockId = '24:6F:28:A1:B2:C3';
      await expectLater(
        transport.provisionInit(lockId),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.notBonded,
          ),
        ),
      );
      await transport.bond(lockId);
      final seed = await transport.provisionInit(lockId);
      expect(seed.deviceId, _fixedDeviceId);
    });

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
          service.pairLock(lock: alreadyPaired),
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
        service.pairLock(lock: lock),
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

    test('seed is saved before CMD_PROVISION_CONFIRM, which carries '
        'confirm_magic under confirm_nonce', () async {
      final store = CredentialStore(MemorySecretStore());
      LockCredentials? storedAtConfirm;
      Uint8List? sent;
      final spy = _ConfirmSpy(
        _mockWithFixedSeed(),
        onConfirm: (frame) async {
          storedAtConfirm = await store.load();
          sent = frame;
        },
      );
      final service = PairingService(transport: spy, credentialStore: store);
      await service.pairLock(lock: (await service.scanLocks()).first);

      expect(storedAtConfirm?.deviceId, _fixedDeviceId);
      expect(sent!.sublist(0, 4), [0x01, 0x02, 0x01, 0x10]); // Mode B header
      final opened = BleFrameCodec(BleKeys.derive(_fixedSeed, _fixedDeviceId))
          .decryptBleFrame(rawFrame: sent!, nonce: spy.lastSeed!.confirmNonce);
      expect(opened.opcode, BleOpcode.cmdProvisionConfirm);
      expect(opened.plaintext, [0x31, 0x30, 0x4B, 0x4F]); // 0x4F4B3031 LE
      // Another seed's keys cannot open it.
      expect(
        () => BleFrameCodec(
          BleKeys.derive(
            MockLockTransport.demoMasterSeed,
            MockLockTransport.demoDeviceId,
          ),
        ).decryptBleFrame(rawFrame: sent!, nonce: spy.lastSeed!.confirmNonce),
        throwsA(isA<BleFrameException>()),
      );
      expect(await store.load(), isNotNull);
    });

    test(
      'RESP_ERR to CONFIRM wipes the saved seed; lock stays in SETUP',
      () async {
        final mock = _mockWithFixedSeed()
          ..forcedConfirmErrorCode = BleErrorCode.storageFail;
        final secrets = MemorySecretStore();
        final service = PairingService(
          transport: mock,
          credentialStore: CredentialStore(secrets),
        );
        await expectLater(
          service.pairLock(lock: (await service.scanLocks()).first),
          throwsA(
            isA<ProvisioningException>()
                .having(
                  (e) => e.failure,
                  'failure',
                  ProvisioningFailure.confirmFailed,
                )
                .having(
                  (e) => e.protocolErrorCode,
                  'code',
                  BleErrorCode.storageFail,
                )
                .having((e) => e.message, 'message', contains('0x06')),
          ),
        );
        expect(await CredentialStore(secrets).load(), isNull);
        expect(await secrets.read('lock.master_seed.v1'), isNull);
        expect((await mock.scanLocks()).first.inSetupMode, isTrue);
      },
    );

    test(
      'a forged or garbled RESP_OK is a failure and wipes the seed',
      () async {
        for (final rewrite in <Uint8List Function(Uint8List)>[
          (r) => Uint8List.fromList(r)..[r.length - 1] ^= 0x01, // tag bit
          (r) => Uint8List.fromList(r)..[25] ^= 0x01, // ciphertext bit
          (r) => Uint8List(52), // all zero
          (r) => Uint8List(0), // nothing
        ]) {
          final secrets = MemorySecretStore();
          final service = PairingService(
            transport: _ConfirmSpy(_mockWithFixedSeed(), rewriteReply: rewrite),
            credentialStore: CredentialStore(secrets),
          );
          await expectLater(
            service.pairLock(lock: (await service.scanLocks()).first),
            throwsA(
              isA<ProvisioningException>().having(
                (e) => e.failure,
                'failure',
                ProvisioningFailure.confirmFailed,
              ),
            ),
          );
          expect(await CredentialStore(secrets).load(), isNull);
        }
      },
    );

    test('RESP_ERR uses the firmware layout: 01 FF 02 02 ref code', () {
      final err = BleRespErr(
        refOpcode: BleOpcode.cmdProvisionConfirm,
        code: BleErrorCode.storageFail,
      );
      expect(err.toFrame(), [0x01, 0xFF, 0x02, 0x02, 0x02, 0x06]);
      final parsed = BleRespErr.tryParse(err.toFrame())!;
      expect(parsed.refOpcode, BleOpcode.cmdProvisionConfirm);
      expect(parsed.code, BleErrorCode.storageFail);
      // The old 1-byte SPEC layout and encrypted frames are not parsed.
      expect(
        BleRespErr.tryParse(Uint8List.fromList([0x01, 0xFF, 0x02, 0x01, 6])),
        isNull,
      );
      expect(
        BleRespErr.tryParse(
          Uint8List.fromList([0x01, 0xFF, 0x03, 0x02, 0x02, 0x06]),
        ),
        isNull,
      );
    });

    test(
      'RESP_ERR for another command or in the old layout: fails, no code',
      () async {
        for (final reply in [
          BleRespErr(
            refOpcode: BleOpcode.cmdUnpair,
            code: BleErrorCode.storageFail,
          ).toFrame(),
          Uint8List.fromList([0x01, 0xFF, 0x02, 0x01, 0x06]),
        ]) {
          final secrets = MemorySecretStore();
          final service = PairingService(
            transport: _ConfirmSpy(
              _mockWithFixedSeed(),
              rewriteReply: (_) => reply,
            ),
            credentialStore: CredentialStore(secrets),
          );
          await expectLater(
            service.pairLock(lock: (await service.scanLocks()).first),
            throwsA(
              isA<ProvisioningException>()
                  .having(
                    (e) => e.failure,
                    'failure',
                    ProvisioningFailure.confirmFailed,
                  )
                  .having((e) => e.protocolErrorCode, 'code', isNull),
            ),
          );
          expect(await CredentialStore(secrets).load(), isNull);
        }
      },
    );

    test('CONFIRM nonce is single-use: a replayed frame is refused', () async {
      Uint8List? sent;
      final mock = _mockWithFixedSeed();
      final service = PairingService(
        transport: _ConfirmSpy(mock, onConfirm: (f) async => sent = f),
        credentialStore: CredentialStore(MemorySecretStore()),
      );
      final lock = (await service.scanLocks()).first;
      await service.pairLock(lock: lock);
      final replay = await mock.provisionConfirm(lock.id, sent!);
      expect(replay, [
        0x01,
        0xFF,
        0x02,
        0x02,
        BleOpcode.cmdProvisionConfirm,
        BleErrorCode.invalidState,
      ]);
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
      'scan, wrong passkey in OS dialog fails, OLED passkey succeeds, save '
      'seed, update app',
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
        expect(find.text('Chế độ demo'), findsOneWidget);

        // Open Pairing tab.
        await tester.tap(find.byIcon(Icons.bluetooth_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Ghép đôi khóa'), findsOneWidget);
        expect(find.text('Chưa ghép đôi khóa'), findsOneWidget);
        expect(find.textContaining('RESP_'), findsNothing);
        expect(find.textContaining('CMD_'), findsNothing);
        expect(find.textContaining('byte'), findsNothing);

        // Scan locks.
        await tester.tap(find.byKey(const ValueKey('scan-locks')));
        await tester.pumpAndSettle();
        expect(find.text('SmartLock-B2C3'), findsOneWidget);
        expect(find.text('SmartLock-AD02'), findsOneWidget);
        expect(find.textContaining('dBm'), findsNothing);
        expect(find.textContaining('24:6F:28:A1:B2:C3'), findsNothing);

        // Tapping an already-provisioned lock refuses selection.
        await tester.tap(find.byKey(const ValueKey('lock-24:6F:28:DE:AD:02')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('pair-submit')), findsNothing);

        // Select the SETUP-mode lock.
        await tester.tap(find.byKey(const ValueKey('lock-24:6F:28:A1:B2:C3')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('mock-oled-passkey')), findsOneWidget);
        expect(find.textContaining('482 915'), findsOneWidget);

        Future<void> submitPasskey(String code) async {
          final submit = find.byKey(const ValueKey('pair-submit'));
          await tester.ensureVisible(submit);
          await tester.pumpAndSettle();
          await tester.tap(submit);
          await _answerOsDialog(tester, code);
          await tester.pumpAndSettle();
        }

        // The app itself has no passkey field: only the OS dialog asks.
        expect(find.byType(TextField), findsNothing);

        // Enter wrong 6-digit passkey -> failure banner, nothing saved.
        await submitPasskey('111111');
        expect(find.text('Ghép đôi thất bại'), findsOneWidget);
        expect(
          find.textContaining('6 số trên màn hình khóa'),
          findsAtLeastNWidgets(1),
        );
        expect(transport.isBonded('24:6F:28:A1:B2:C3'), isFalse);
        expect(await CredentialStore(secrets).load(), isNull);
        expect(find.text('Chế độ demo'), findsOneWidget);

        // Enter the correct OLED passkey -> success banner, seed saved, app updated.
        await submitPasskey('482915');
        expect(find.text('Ghép đôi thành công'), findsOneWidget);
        expect(find.text('Đã ghép đôi'), findsOneWidget);
        expect(find.text('Chế độ demo'), findsNothing);

        // Technical details are hidden until expanded.
        expect(find.textContaining('0x28A1B2C3'), findsNothing);
        final techTile = find.byKey(const ValueKey('pairing-tech-details'));
        await tester.ensureVisible(techTile);
        await tester.pumpAndSettle();
        await tester.tap(techTile);
        await tester.pumpAndSettle();
        expect(find.textContaining('0x28A1B2C3'), findsOneWidget);
        expect(find.textContaining('RESP_PROVISION_SEED'), findsOneWidget);
        expect(find.textContaining('24:6F:28:A1:B2:C3'), findsOneWidget);
        expect(find.textContaining('-48 dBm'), findsOneWidget);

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
      final submit = find.byKey(const ValueKey('pair-submit'));
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await _answerOsDialog(tester, '482915');
      await tester.pumpAndSettle();

      expect(find.text('Ghép đôi thất bại'), findsOneWidget);
      expect(
        find.textContaining('Không lưu được thông tin khóa trên điện thoại'),
        findsAtLeastNWidgets(1),
      );
      expect(find.text('Chế độ demo'), findsOneWidget);
    });

    testWidgets(
      'lock refusing CONFIRM shows failure and stays in Chế độ demo',
      (tester) async {
        tester.view.physicalSize = const Size(360, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final secrets = MemorySecretStore();
        await tester.pumpWidget(
          _buildApp(
            transport: _mockWithFixedSeed()
              ..forcedConfirmErrorCode = BleErrorCode.hmacFailed,
            secrets: secrets,
          ),
        );
        await tester.pumpAndSettle();
        await _pairViaUi(tester);
        await tester.pumpAndSettle();

        expect(find.text('Ghép đôi thất bại'), findsOneWidget);
        expect(
          find.textContaining('Khóa chưa xác nhận ghép đôi'),
          findsAtLeastNWidgets(1),
        );
        expect(find.textContaining('CMD_PROVISION_CONFIRM'), findsNothing);
        expect(find.text('Chế độ demo'), findsOneWidget);
        expect(await CredentialStore(secrets).load(), isNull);

        // Technical details carry the raw command error once expanded.
        await tester.pumpAndSettle(const Duration(seconds: 5));
        final techTile = find.byKey(const ValueKey('pairing-tech-details'));
        await tester.scrollUntilVisible(
          techTile,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(techTile);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('CMD_PROVISION_CONFIRM'),
          findsAtLeastNWidgets(1),
        );
      },
    );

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

      expect(find.text('Không tìm được khóa'), findsOneWidget);
    });
  });
}
