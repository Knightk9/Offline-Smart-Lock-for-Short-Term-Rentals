import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/app_setup.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/demo_mode.dart';
import 'package:smart_lock_owner/guests/guest_book.dart';
import 'package:smart_lock_owner/security/credential_store.dart';
import 'package:smart_lock_owner/security/secret_store.dart';
import 'package:smart_lock_owner/transport/ble_config.dart';
import 'package:smart_lock_owner/transport/ble_radio.dart';
import 'package:smart_lock_owner/transport/flutter_blue_lock_transport.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';

const _lockId = 'AA:BB:CC:DD:EE:FF';

/// Fake radio that records every call in order. A step named in [failAt]
/// throws, one in [hangAt] never finishes; writes get a RESP_NONCE back.
/// With [now] (fake time) each step also records when it started in [at].
final class _RecordingRadio implements BleRadio {
  _RecordingRadio({
    this.failAt,
    this.hangAt,
    this.missingService = false,
    this.now,
  });

  final String? failAt;
  final String? hangAt;
  final bool missingService;
  final Duration Function()? now;
  final calls = <String>[];
  final at = <String, Duration>{};
  void Function(List<int>)? _onPacket;
  bool _connected = false;
  int _mtu = 23;

  Future<void> _run(String name) async {
    calls.add(name);
    if (now case final now?) at[name] = now();
    if (name == hangAt) await Completer<void>().future;
    if (name == failAt) throw StateError('$name failed');
  }

  @override
  Future<void> scan({
    required String serviceUuid,
    required Duration timeout,
    required bool checkLocationServices,
    required void Function(BleAdvert advert) onAdvert,
  }) async => calls.add('scan');

  @override
  Future<void> connect(String deviceId, {required Duration timeout}) async {
    await _run('connect');
    _connected = true;
  }

  @override
  Future<void> bond({required Duration timeout}) => _run('bond');

  @override
  Future<void> discoverServices({required Duration timeout}) async {
    await _run('discover');
    if (missingService) {
      throw const BleServiceMissingException(BleConfig.serviceUuid);
    }
  }

  @override
  Future<void> enableNotify(
    void Function(List<int> packet) onPacket, {
    required Duration timeout,
  }) async {
    await _run('notify');
    _onPacket = onPacket;
  }

  @override
  Future<int> requestMtu(int mtu, {required Duration timeout}) async {
    await _run('mtu:$mtu');
    return _mtu = mtu;
  }

  @override
  Future<void> write(List<int> packet) async {
    calls.add('write:0x${packet[1].toRadixString(16)}');
    // RESP_NONCE, Mode A, 26-byte payload.
    scheduleMicrotask(
      () => _onPacket?.call([
        BleFrameCodec.version,
        BleOpcode.respNonce,
        0,
        26,
        ...List.filled(26, 0),
      ]),
    );
  }

  @override
  int get mtu => _mtu;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
    _connected = false;
    _mtu = 23;
  }

  @override
  Future<bool> removeBond(String deviceId) async => false;
}

/// [settle] defaults to zero so tests that don't look at the post-bond
/// wait stay fast; the order tests below use the real delay on fake time.
FlutterBlueLockTransport _transport(
  _RecordingRadio radio, {
  BleStepTimeouts timeouts = const BleStepTimeouts(),
  Duration settle = Duration.zero,
}) => FlutterBlueLockTransport(
  lockId: _lockId,
  radio: radio,
  timeouts: timeouts,
  postEncryptionSettle: settle,
);

const _steps = ['connect', 'bond', 'discover', 'notify', 'mtu:247'];
const _settle = BleConfig.postEncryptionSettleDelay;
const _oneMs = Duration(milliseconds: 1);

void main() {
  group('link opens one step at a time', () {
    test('connect → bond → settle 500 ms → discover → notify → MTU 247 → '
        'command', () {
      fakeAsync((async) {
        final radio = _RecordingRadio(now: () => async.elapsed);
        var done = false;
        // The transport's own default delay, not the test helper's zero.
        FlutterBlueLockTransport(
          lockId: _lockId,
          radio: radio,
        ).hello().then((_) => done = true);

        async.flushMicrotasks();
        expect(radio.calls, [
          'disconnect', // Any old link is closed first.
          'connect',
          'bond',
        ], reason: 'link encrypted, now settling');

        async.elapse(_settle - _oneMs);
        expect(radio.calls.last, 'bond', reason: 'no discovery before 500 ms');

        async.elapse(_oneMs);
        expect(radio.calls, [
          'disconnect',
          ..._steps,
          'write:0x${BleOpcode.cmdHello.toRadixString(16)}',
        ]);
        expect(radio.at['discover']! - radio.at['bond']!, _settle);
        expect(
          radio.at['notify'],
          radio.at['discover'],
          reason: 'the settle is only before discovery',
        );
        expect(done, isTrue);
      });
    });

    test('the settle delay is 500 ms', () {
      expect(_settle, const Duration(milliseconds: 500));
      expect(
        FlutterBlueLockTransport(radio: _RecordingRadio()).postEncryptionSettle,
        _settle,
      );
    });

    test('a failed bond does not wait to settle', () {
      fakeAsync((async) {
        final radio = _RecordingRadio(failAt: 'bond');
        Object? error;
        FlutterBlueLockTransport(
          lockId: _lockId,
          radio: radio,
        ).hello().then<void>((_) {}, onError: (Object e) => error = e);
        async.flushMicrotasks();
        expect(error, isA<BleTransportException>());
        expect(radio.calls, ['disconnect', 'connect', 'bond', 'disconnect']);
        expect(async.pendingTimers, isEmpty, reason: 'no settle timer left');
      });
    });

    test('nothing asks for an MTU before the link is encrypted', () async {
      final radio = _RecordingRadio();
      await _transport(radio).hello();
      final mtuAt = radio.calls.indexWhere((c) => c.startsWith('mtu'));
      expect(mtuAt, greaterThan(radio.calls.indexOf('bond')));
      expect(mtuAt, greaterThan(radio.calls.indexOf('notify')));
      expect(
        radio.calls.where((c) => c.startsWith('mtu')),
        hasLength(1),
        reason: 'connect itself requests no MTU',
      );
    });

    test('an open link is reused for the next exchange', () async {
      final radio = _RecordingRadio();
      final transport = _transport(radio);
      await transport.hello();
      radio.calls.clear();
      await transport.hello();
      expect(radio.calls, ['write:0x${BleOpcode.cmdHello.toRadixString(16)}']);
    });

    for (final (i, step) in _steps.indexed) {
      test('a failed $step stops there and names the step', () async {
        final radio = _RecordingRadio(failAt: step);
        final error = await _transport(radio)
            .hello()
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(error, isA<BleTransportException>());
        final e = error! as BleTransportException;
        expect(e.step, BleLinkStep.values[i]);
        expect(e.message, contains(BleLinkStep.values[i].label));
        expect(radio.calls, [
          'disconnect',
          ..._steps.take(i + 1),
          'disconnect',
        ], reason: 'no later step, no write, link closed');
      });
    }

    test('a step that hangs times out with its name', () async {
      final radio = _RecordingRadio(hangAt: 'bond');
      final transport = _transport(
        radio,
        timeouts: const BleStepTimeouts(bond: Duration(milliseconds: 20)),
      );
      await expectLater(
        transport.hello(),
        throwsA(
          isA<BleTransportException>()
              .having((e) => e.step, 'step', BleLinkStep.bond)
              .having((e) => e.message, 'message', contains('quá thời gian')),
        ),
      );
      expect(radio.calls, ['disconnect', 'connect', 'bond', 'disconnect']);
    });

    test('a command without an open link is not written', () async {
      final radio = _RecordingRadio();
      await expectLater(
        _transport(radio).command(Uint8List(4)),
        throwsA(isA<BleTransportException>()),
      );
      expect(radio.calls.where((c) => c.startsWith('write')), isEmpty);
    });
  });

  group('pairing names the failed step', () {
    test('bond fails → bondingFailed', () async {
      final radio = _RecordingRadio(failAt: 'bond');
      await expectLater(
        _transport(radio).bond(_lockId),
        throwsA(
          isA<ProvisioningException>()
              .having(
                (e) => e.failure,
                'failure',
                ProvisioningFailure.bondingFailed,
              )
              .having((e) => e.message, 'message', contains('Ghép đôi')),
        ),
      );
    });

    test('no Tunnel service → lockNotFound', () async {
      final radio = _RecordingRadio(missingService: true);
      await expectLater(
        _transport(radio).bond(_lockId),
        throwsA(
          isA<ProvisioningException>().having(
            (e) => e.failure,
            'failure',
            ProvisioningFailure.lockNotFound,
          ),
        ),
      );
      expect(radio.calls, isNot(contains('notify')));
    });

    test('bond readies the whole link before any command', () async {
      final radio = _RecordingRadio();
      await _transport(radio).bond(_lockId);
      expect(radio.calls, ['disconnect', ..._steps]);
    });
  });

  group('scan accepts SLOCK-XXXX with the service UUID', () {
    BleAdvert advert({
      String name = 'SLOCK-C3D4',
      List<String>? uuids,
      int? state,
    }) => BleAdvert(
      id: _lockId,
      name: name,
      serviceUuids: uuids ?? [BleConfig.serviceUuid.toLowerCase()],
      manufacturerData: {
        if (state != null) BleConfig.manufacturerId: [state],
      },
      rssi: -60,
    );

    test('name and service match', () {
      final lock = FlutterBlueLockTransport.lockFromAdvert(advert(state: 1))!;
      expect(lock.name, 'SLOCK-C3D4');
      expect(lock.state, LockAdvertisingState.provisionedNormal);
      expect(
        FlutterBlueLockTransport.lockFromAdvert(advert(state: 0))!.state,
        LockAdvertisingState.unprovisionedSetup,
      );
    });

    test('other names are skipped', () {
      for (final name in ['', 'SLOCK-', 'SLOCK-c3d4', 'SLOCK-C3D45', 'LOCK']) {
        expect(
          FlutterBlueLockTransport.lockFromAdvert(advert(name: name)),
          isNull,
          reason: name,
        );
      }
    });

    test('a SLOCK name without the service UUID is skipped', () {
      expect(
        FlutterBlueLockTransport.lockFromAdvert(advert(uuids: const [])),
        isNull,
      );
    });
  });

  group('app setup without the DEMO flag', () {
    setUp(() => DemoMode.enabled = false);
    tearDown(() => DemoMode.enabled = DemoMode.fromEnvironment);

    test('uses the BLE transport pointed at the paired lock', () async {
      final secrets = MemorySecretStore();
      await CredentialStore(secrets).savePairing(
        LockCredentials(deviceId: 0xA1B2C3D4, masterSeed: Uint8List(32)),
        name: 'SLOCK-C3D4',
        lockId: _lockId,
      );
      final setup = await loadAppSetup(
        secrets: secrets,
        guestFile: MemoryGuestStorage(),
      );
      expect(
        setup.transport,
        isA<FlutterBlueLockTransport>().having(
          (t) => t.lockId,
          'lockId',
          _lockId,
        ),
      );
    });

    test('unpaired: the BLE transport scans for a lock', () async {
      final setup = await loadAppSetup(
        secrets: MemorySecretStore(),
        guestFile: MemoryGuestStorage(),
      );
      expect(
        setup.transport,
        isA<FlutterBlueLockTransport>().having((t) => t.lockId, 'lockId', null),
      );
    });
  });
}
