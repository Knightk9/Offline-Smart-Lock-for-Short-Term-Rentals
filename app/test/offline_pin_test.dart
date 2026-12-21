import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';

// Expected values come from an independent Python reference of SPEC §2.1–2.2
// (hmac/hashlib). Replace with tests/vectors/crypto_vectors_v1.json once TV4
// publishes it.
const _deviceId = 0xA1B2C3D4;
final _seed = Uint8List.fromList(List.generate(32, (i) => i));
const _hour = 499111; // 2026-12-09 07:00 UTC

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final kPin = deriveKPin(_seed, _deviceId);
  final engine = OfflinePinEngine(kPin: kPin);

  String gen(PinType type, int d, {int hour = _hour}) =>
      engine.generateOfflinePin(
        deviceId: _deviceId,
        startHourUtc: hour,
        durationHours: d,
        type: type,
      );

  test('HKDF-SHA256 matches RFC 5869 test case 1', () {
    final okm = hkdfSha256(
      ikm: List.filled(22, 0x0b),
      salt: List.generate(13, (i) => i),
      info: List.generate(10, (i) => 0xf0 + i),
      length: 42,
    );
    expect(
      _hex(okm),
      '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf'
      '34007208d5b887185865',
    );
  });

  test('K_PIN uses device_id big-endian as salt', () {
    expect(
      _hex(kPin),
      '5ac9c5a31bbd621fcea2038dc569f5d1d8d3f592c112026f5574975dcc32082f',
    );
    expect(deriveKPin(_seed, 0xD4C3B2A1), isNot(kPin));
  });

  test('hour index is floor(UTC seconds / 3600)', () {
    final start = DateTime.fromMillisecondsSinceEpoch(
      1796799600 * 1000,
      isUtc: true,
    );
    expect(hourFromUtc(start), _hour);
    expect(hourFromUtc(start.add(const Duration(seconds: 3599))), _hour);
    expect(hourFromUtc(start.add(const Duration(hours: 1))), _hour + 1);
    expect(() => hourFromUtc(start.toLocal()), throwsArgumentError);
  });

  test('known PINs for Duration, One-time and Permanent', () {
    expect(gen(PinType.duration, 1), '831753121');
    expect(gen(PinType.duration, 24), '956481967');
    expect(gen(PinType.duration, 672), '150759067');
    expect(gen(PinType.oneTime, 0), '503215314');
    expect(gen(PinType.permanent, 0), '009485750');
  });

  test('PINs are always 9 digits, keeping leading zeros', () {
    expect(gen(PinType.duration, 24, hour: 499115), '052041971');
    for (var h = _hour; h < _hour + 200; h++) {
      expect(gen(PinType.oneTime, 0, hour: h), matches(RegExp(r'^\d{9}$')));
    }
  });

  test('cycle-walking repeats the 6-round Feistel until < 10^9', () {
    final walked = engine.encryptWithWalks(
      deviceId: _deviceId,
      startHourUtc: 499480,
      durationHours: 24,
      type: PinType.duration,
    );
    expect(walked.walks, 3);
    expect(walked.pin, 621566727);
    final direct = engine.encryptWithWalks(
      deviceId: _deviceId,
      startHourUtc: _hour,
      durationHours: 24,
      type: PinType.duration,
    );
    expect(direct.walks, 1);
  });

  test('decrypt round-trips and authenticates', () {
    final cases = [
      (PinType.duration, 1),
      (PinType.duration, 672),
      (PinType.oneTime, 0),
      (PinType.permanent, 0),
    ];
    for (final (type, d) in cases) {
      final pin = gen(type, d);
      final info = engine.decodeOfflinePin(
        deviceId: _deviceId,
        startHourUtc: _hour,
        pin: pin,
      );
      expect(info, (type: type, durationHours: d), reason: '$type $d');
    }
    final walked = engine.decodeOfflinePin(
      deviceId: _deviceId,
      startHourUtc: 499480,
      pin: '621566727',
    );
    expect(walked, (type: PinType.duration, durationHours: 24));
  });

  test('wrong hour, device, key or digit is rejected', () {
    final pin = gen(PinType.duration, 24);
    expect(
      engine.decodeOfflinePin(
        deviceId: _deviceId,
        startHourUtc: _hour + 1,
        pin: pin,
      ),
      isNull,
    );
    expect(
      engine.decodeOfflinePin(deviceId: 1, startHourUtc: _hour, pin: pin),
      isNull,
    );
    final otherKey = OfflinePinEngine(kPin: deriveKPin(_seed, 1));
    expect(
      otherKey.decodeOfflinePin(
        deviceId: _deviceId,
        startHourUtc: _hour,
        pin: pin,
      ),
      isNull,
    );
    final last = int.parse(pin[8]);
    final typo = '${pin.substring(0, 8)}${(last + 1) % 10}';
    expect(
      engine.decodeOfflinePin(
        deviceId: _deviceId,
        startHourUtc: _hour,
        pin: typo,
      ),
      isNull,
    );
    for (final bad in ['', '12345678', '1234567890', '12345678a']) {
      expect(
        engine.decodeOfflinePin(
          deviceId: _deviceId,
          startHourUtc: _hour,
          pin: bad,
        ),
        isNull,
      );
    }
  });

  test('rejects out-of-range inputs', () {
    expect(() => gen(PinType.duration, 0), throwsRangeError);
    expect(() => gen(PinType.duration, 673), throwsRangeError);
    expect(() => gen(PinType.oneTime, 5), throwsArgumentError);
    expect(() => gen(PinType.permanent, 1), throwsArgumentError);
    expect(() => gen(PinType.oneTime, 0, hour: -1), throwsRangeError);
    expect(
      () => engine.generateOfflinePin(
        deviceId: 0x100000000,
        startHourUtc: _hour,
        durationHours: 0,
        type: PinType.permanent,
      ),
      throwsRangeError,
    );
    expect(() => OfflinePinEngine(kPin: Uint8List(16)), throwsArgumentError);
    expect(() => deriveKPin(Uint8List(31), _deviceId), throwsArgumentError);
  });
}
