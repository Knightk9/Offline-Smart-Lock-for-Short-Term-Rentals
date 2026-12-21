import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/logs/log_sync.dart';
import 'package:smart_lock_owner/main.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';
import 'package:smart_lock_owner/transport/mock_lock_transport.dart';

/// Counts sync attempts and can fail on demand. Every log page opens its
/// own HELLO session, so a sync is counted only when the app asks for
/// `CMD_GET_LOGS` with `start_idx = 0` (the frame is opened with the demo
/// keys the app uses). [fail] makes that command fail after the count.
final class _SpyTransport implements LockTransport {
  _SpyTransport(this.inner);
  final MockLockTransport inner;
  int syncs = 0;
  bool fail = false;
  Uint8List? _nonce;

  @override
  Future<LockHello> hello() async {
    final hello = await inner.hello();
    _nonce = Uint8List.fromList(hello.nonce);
    return hello;
  }

  @override
  Future<Uint8List> command(Uint8List frame) async {
    final request = BleFrameCodec(MockLockTransport.demoKeys)
        .decryptBleFrame(rawFrame: frame, nonce: _nonce!);
    if (request.opcode == BleOpcode.cmdGetLogs &&
        ByteData.sublistView(request.plaintext).getUint16(0, Endian.little) ==
            0) {
      syncs++;
    }
    if (fail) throw const LogSyncException('lock unreachable');
    return inner.command(frame);
  }

  @override
  Future<List<DiscoveredLock>> scanLocks() => inner.scanLocks();

  @override
  Future<void> bond(String lockId) => inner.bond(lockId);

  @override
  Future<ProvisionSeed> provisionInit(String lockId) =>
      inner.provisionInit(lockId);

  @override
  Future<Uint8List> provisionConfirm(String lockId, Uint8List frame) =>
      inner.provisionConfirm(lockId, frame);

  @override
  Future<Uint8List> unpair(Uint8List frame) => inner.unpair(frame);
}

Future<void> _openLogs(WidgetTester tester, LockTransport transport) async {
  tester.view.physicalSize = const Size(360, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    OwnerApp(
      transport: transport,
      pinEngine: OfflinePinEngine(
        kPin: deriveKPin(
          MockLockTransport.demoMasterSeed,
          MockLockTransport.demoDeviceId,
        ),
      ),
      deviceId: MockLockTransport.demoDeviceId,
      guestBook: GuestBook(
        kPin: deriveKPin(
          MockLockTransport.demoMasterSeed,
          MockLockTransport.demoDeviceId,
        ),
        storage: MemoryGuestStorage(),
      ),
      clock: () => DateTime(2026, 12, 9, 14, 5),
    ),
  );
  await tester.tap(find.byIcon(Icons.history_rounded));
  await tester.pumpAndSettle();
}

IconButton _syncButton(WidgetTester tester) =>
    tester.widget<IconButton>(find.byKey(const ValueKey('sync')));

void main() {
  testWidgets('sync button calls syncLogs, spins ~0.5 s, then reports', (
    tester,
  ) async {
    final spy = _SpyTransport(
      MockLockTransport(latency: const Duration(milliseconds: 500)),
    );
    await _openLogs(tester, spy);
    expect(spy.syncs, 1); // Initial sync when the screen opens.
    expect(find.text('Đã cập nhật 8 mục lúc 14:05'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing); // No toast on auto-sync.

    await tester.tap(find.byTooltip('Cập nhật'));
    await tester.pump();
    expect(find.byKey(const ValueKey('sync-progress')), findsOneWidget);
    expect(find.text('Đang cập nhật…'), findsOneWidget);
    expect(_syncButton(tester).onPressed, isNull);
    // The old records stay visible while syncing.
    expect(find.text('Mục 1–6 / 8'), findsOneWidget);

    // A second tap while busy does not start another sync.
    await tester.tap(find.byTooltip('Cập nhật'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('sync-progress')), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    // Counted once GET_LOGS(start_idx 0) goes out, after the HELLO latency;
    // the tap while busy did not start a third sync.
    expect(spy.syncs, 2);
    expect(find.byKey(const ValueKey('sync-progress')), findsNothing);
    expect(_syncButton(tester).onPressed, isNotNull);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('Đã cập nhật 8 mục lúc 14:05'),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('sync-status'))).data,
      'Đã cập nhật 8 mục lúc 14:05',
    );
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('failed sync shows an error and keeps the old log', (
    tester,
  ) async {
    final spy = _SpyTransport(MockLockTransport());
    await _openLogs(tester, spy);
    spy.fail = true;
    await tester.tap(find.byTooltip('Cập nhật'));
    await tester.pumpAndSettle();
    expect(spy.syncs, 2);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('Chưa cập nhật được'),
      ),
      findsOneWidget,
    );
    expect(find.text('Mục 1–6 / 8'), findsOneWidget);
    expect(_syncButton(tester).onPressed, isNotNull);
  });

  testWidgets('first sync failing shows retry, which recovers', (tester) async {
    final spy = _SpyTransport(MockLockTransport())..fail = true;
    await _openLogs(tester, spy);
    expect(find.text('Không tải được nhật ký.'), findsOneWidget);
    spy.fail = false;
    await tester.tap(find.text('Thử lại'));
    await tester.pumpAndSettle();
    expect(spy.syncs, 2);
    expect(find.text('Nhật ký nguyên vẹn'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text('Đã cập nhật 8 mục lúc 14:05'),
      ),
      findsOneWidget,
    );
  });
}
