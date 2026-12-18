import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/lock/lock_client.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/screens/pin_screen.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Map<String, dynamic> _v4() =>
    (jsonDecode(
          File('../tests/vectors/crypto_vectors_v1.json').readAsStringSync(),
        ) as Map<String, dynamic>)['vector_04_ble_cmd_blacklist_pin']
        as Map<String, dynamic>;

final _keys = MockLockTransport.demoKeys;
final _kPin = deriveKPin(
  MockLockTransport.demoMasterSeed,
  MockLockTransport.demoDeviceId,
);
final _at = DateTime.utc(2026, 12, 9, 7, 25);

Future<IssuedPin> _issue(GuestBook book, String name, {String? pin}) =>
    book.add(
      guestName: name,
      pin:
          pin ??
          OfflinePinEngine(kPin: _kPin).generateOfflinePin(
            deviceId: MockLockTransport.demoDeviceId,
            startHourUtc: hourFromUtc(_at),
            durationHours: 24,
            type: PinType.duration,
          ),
      type: PinType.duration,
      startHourUtc: hourFromUtc(_at),
      durationHours: 24,
      issuedAt: _at,
    );

void main() {
  group('vector_04 CMD_BLACKLIST_PIN', () {
    test('payload is pin_hash[8B] || expire_hour_utc u32LE', () {
      final v = _v4();
      final payload = LockClient.blacklistPinPayload(
        _bytes(v['target_pin_hash_8b_hex'] as String),
        v['expire_hour_utc'] as int,
      );
      final f = v['cmd_blacklist_pin'] as Map<String, dynamic>;
      expect(_hex(payload), f['plaintext_hex']);
    });

    test('frame matches byte for byte; the mock lock refuses the tampered '
        'tag', () async {
      final v = _v4();
      final f = v['cmd_blacklist_pin'] as Map<String, dynamic>;
      final nonce = _bytes(v['nonce_hex'] as String);
      final codec = BleFrameCodec(_keys);
      final frame = codec.encryptBleFrame(
        opcode: BleOpcode.cmdBlacklistPin,
        flags: 0,
        nonce: nonce,
        plaintext: LockClient.blacklistPinPayload(
          _bytes(v['target_pin_hash_8b_hex'] as String),
          v['expire_hour_utc'] as int,
        ),
        iv: _bytes(f['iv_hex'] as String),
      );
      expect(_hex(frame), f['full_frame_hex']);
      expect(frame.length, f['total_bytes']);
      expect(
        () => codec.decryptBleFrame(
          rawFrame: _bytes(v['tampered_tag_1bit_hex'] as String),
          nonce: nonce,
        ),
        throwsA(
          isA<BleFrameException>().having(
            (e) => e.error,
            'error',
            BleFrameError.hmacFailed,
          ),
        ),
      );
    });

    test('a hash that is not 8 bytes is not sent', () {
      expect(
        () => LockClient.blacklistPinPayload(Uint8List(7), 1),
        throwsArgumentError,
      );
    });
  });

  test('expire_hour_utc follows the PIN type', () {
    IssuedPin pin(PinType type, int hours) => IssuedPin(
      guestName: 'A',
      pin: '123456789',
      type: type,
      startHourUtc: 1000,
      durationHours: hours,
      shortId: '00000000',
      issuedAt: _at,
    );
    expect(pin(PinType.duration, 48).expireHourUtc, 1048);
    expect(pin(PinType.oneTime, 0).expireHourUtc, 1024);
    expect(pin(PinType.permanent, 0).expireHourUtc, 0xFFFFFFFF);
  });

  group('mock lock', () {
    test('blacklists the hash, logs 0x07 and refuses the PIN after', () async {
      final mock = MockLockTransport();
      final book = GuestBook(kPin: _kPin, storage: MemoryGuestStorage());
      final entry = await _issue(book, 'An');
      final hash = book.pinHashOf(entry.pin);

      final status = await LockClient(
        mock,
        _keys,
      ).blacklistPin(hash, entry.expireHourUtc);
      expect(status.ackOpcode, BleOpcode.cmdBlacklistPin);
      expect(mock.blacklistedUntil(hash), entry.expireHourUtc);

      mock.simulatePinUnlock(entry.pin, at: _at);
      final log = (await syncLogs(mock, _keys)).records;
      expect(log.reversed.elementAt(1).eventType, 0x07);
      expect(_hex(log.reversed.elementAt(1).pinShortId), entry.shortId);
      expect(log.last.eventType, 0x04); // Revoked PIN refused.
      expect(_hex(log.last.pinShortId), entry.shortId);
    });

    test('a full blacklist (32) answers ERR_STORAGE_FAIL', () async {
      final mock = MockLockTransport();
      final client = LockClient(mock, _keys);
      for (var i = 0; i < MockLockTransport.blacklistCapacity; i++) {
        await client.blacklistPin(Uint8List(8)..[0] = i, 1);
      }
      // Updating an existing hash still works.
      await client.blacklistPin(Uint8List(8), 2);
      await expectLater(
        client.blacklistPin(Uint8List(8)..[0] = 0xff, 1),
        throwsA(
          isA<LockCommandException>().having(
            (e) => e.code,
            'code',
            BleErrorCode.storageFail,
          ),
        ),
      );
    });
  });

  group('guest book', () {
    test('markRevoked persists, and a revoked PIN is never "usable"', () async {
      final storage = MemoryGuestStorage();
      final book = GuestBook(kPin: _kPin, storage: storage);
      final entry = await _issue(book, 'An');
      expect(book.usableAt(_at, const []), isNotNull);

      await book.markRevoked(entry.pin);
      expect(book.pins.single.revoked, isTrue);
      expect(book.usableAt(_at, const []), isNull);

      final reloaded = GuestBook(kPin: _kPin, storage: storage);
      await reloaded.load();
      expect(reloaded.pins.single.revoked, isTrue);
    });

    test('an old book without the field loads as not revoked', () async {
      final storage = MemoryGuestStorage();
      final book = GuestBook(kPin: _kPin, storage: storage);
      await _issue(book, 'An');
      expect(storage.data, isNot(contains('revoked')));
      await book.load();
      expect(book.pins.single.revoked, isFalse);
    });
  });

  group('Sổ khách', () {
    Future<(MockLockTransport, GuestBook)> pump(
      WidgetTester tester, {
      bool needsPairing = false,
      LockTransport? transport,
    }) async {
      tester.view.physicalSize = const Size(400, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final mock = MockLockTransport();
      final book = GuestBook(kPin: _kPin, storage: MemoryGuestStorage());
      await _issue(book, 'An');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PinScreen(
              engine: OfflinePinEngine(kPin: _kPin),
              deviceId: MockLockTransport.demoDeviceId,
              guestBook: book,
              clock: () => _at,
              needsPairing: needsPairing,
              transport: transport ?? mock,
              keys: _keys,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (mock, book);
    }

    testWidgets('Thu hồi asks first, sends CMD_BLACKLIST_PIN and marks the '
        'PIN revoked', (tester) async {
      final (mock, book) = await pump(tester);
      expect(find.text('Sổ khách'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('revoke-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Huỷ'));
      await tester.pumpAndSettle();
      expect(book.pins.single.revoked, isFalse);

      await tester.tap(find.byKey(const ValueKey('revoke-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();
      expect(book.pins.single.revoked, isTrue);
      expect(find.byKey(const ValueKey('revoked-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('revoke-0')), findsNothing);
      expect(find.text('Đã thu hồi PIN của An.'), findsOneWidget);
      expect(
        mock.blacklistedUntil(book.pinHashOf(book.pins.single.pin)),
        isNotNull,
      );
    });

    testWidgets('the lock refusing the command leaves the PIN active', (
      tester,
    ) async {
      final (_, book) = await pump(
        tester,
        transport: _NoNonce(MockLockTransport()),
      );
      await tester.tap(find.byKey(const ValueKey('revoke-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('revoke-confirm')));
      await tester.pumpAndSettle();
      expect(book.pins.single.revoked, isFalse);
      expect(find.textContaining('Không thu hồi được PIN'), findsOneWidget);
    });

    testWidgets('not paired: Thu hồi is disabled', (tester) async {
      await pump(tester, needsPairing: true);
      final button = tester.widget<TextButton>(
        find.byKey(const ValueKey('revoke-0')),
      );
      expect(button.onPressed, isNull);
    });
  });
}

/// A lock that has lost the HELLO nonce: every command is refused.
final class _NoNonce implements LockTransport {
  _NoNonce(this.inner);
  final MockLockTransport inner;

  @override
  Future<LockHello> hello() => inner.hello();

  @override
  Future<Uint8List> command(Uint8List frame) async {
    await inner.hello(); // A new nonce: the one used by the frame is gone.
    return inner.command(frame);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
