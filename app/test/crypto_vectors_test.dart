// Byte-for-byte checks against TV4's shared vectors (SPEC §9, NFR-04).
//
// Reads the file in place so TV4 updates are picked up automatically.
// Run from app/. Override the path with CRYPTO_VECTORS=/path/to/file.json.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/crypto/ble_frame.dart';
import 'package:smart_lock_owner/crypto/offline_pin.dart';
import 'package:smart_lock_owner/logs/log_chain.dart';
import 'package:smart_lock_owner/transport/lock_transport.dart';

const _defaultPath = '../tests/vectors/crypto_vectors_v1.json';

Map<String, dynamic> _loadVectors() {
  final path = Platform.environment['CRYPTO_VECTORS'] ?? _defaultPath;
  final file = File(path);
  if (!file.existsSync()) {
    fail(
      'Missing $path (cwd ${Directory.current.path}). '
      'Run flutter test from app/, or set CRYPTO_VECTORS.',
    );
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// Wraps raw 20-byte records in a RESP_LOGS payload (SPEC §3.3 metadata) so
/// they go through the app's own parser.
List<LogRecord> _records(List<String> hexRecords) {
  final count = hexRecords.length;
  final payload = Uint8List(LogPage.headerSize + count * LogRecord.size);
  ByteData.sublistView(payload)
    ..setUint16(0, count, Endian.little) // total_logs
    ..setUint16(2, 0, Endian.little) // start_idx
    ..setUint8(4, count);
  for (var i = 0; i < count; i++) {
    payload.setAll(
      LogPage.headerSize + i * LogRecord.size,
      _bytes(hexRecords[i]),
    );
  }
  return LogPage.fromPayload(payload, flags: 0).records;
}

void main() {
  late Map<String, dynamic> v;
  late Uint8List kPin;
  late int deviceId;

  setUpAll(() {
    v = _loadVectors();
    final hkdf = v['vector_01_hkdf_key_derivation'] as Map<String, dynamic>;
    deviceId = hkdf['device_id'] as int;
    kPin = deriveKPin(_bytes(hkdf['master_seed_hex'] as String), deviceId);
  });

  test('frozen config matches the app', () {
    final c = v['frozen_config'] as Map<String, dynamic>;
    expect(c['feistel_bits'], 30);
    expect(c['feistel_rounds'], OfflinePinEngine.rounds);
    expect(c['use_cycle_walking'], isTrue);
    expect(c['enable_variance'], isFalse);
    expect(c['auth_tag_bits'], 17);
    expect(c['log_record_size'], LogRecord.size);
    expect(c['logs_per_page'], LogPage.maxRecords);
  });

  test('vector_01: HKDF K_ENC, K_MAC, K_PIN', () {
    final h = v['vector_01_hkdf_key_derivation'] as Map<String, dynamic>;
    final seed = _bytes(h['master_seed_hex'] as String);
    final salt = _bytes(h['salt_be_hex'] as String);
    expect(salt, [
      deviceId >> 24,
      deviceId >> 16 & 0xff,
      deviceId >> 8 & 0xff,
      deviceId & 0xff,
    ]);
    Uint8List derive(String info, int length) =>
        hkdfSha256(ikm: seed, salt: salt, info: info.codeUnits, length: length);
    expect(_hex(derive('BLE_ENC_V1', 16)), h['k_enc_16b_hex']);
    expect(_hex(derive('BLE_MAC_V1', 32)), h['k_mac_32b_hex']);
    expect(_hex(kPin), h['k_pin_32b_hex']);
  });

  test('vectors 07–10: Time-PIN, cycle-walk steps, PinHash_8B', () {
    final engine = OfflinePinEngine(kPin: kPin);
    final names = v.keys.where((k) => k.contains('_offline_pin_')).toList();
    expect(names, isNotEmpty);
    for (final name in names) {
      final p = v[name] as Map<String, dynamic>;
      final type = PinType.values.firstWhere((t) => t.code == p['pin_type']);
      final d = p['duration_hours'] as int;
      final hour = p['start_hour_utc'] as int;
      final id = p['device_id'] as int;
      final walked = engine.encryptWithWalks(
        deviceId: id,
        startHourUtc: hour,
        durationHours: d,
        type: type,
      );
      final pin = engine.generateOfflinePin(
        deviceId: id,
        startHourUtc: hour,
        durationHours: d,
        type: type,
      );
      expect(pin, p['pin_code'], reason: name);
      expect(walked.walks, p['cycle_walk_steps'], reason: name);
      expect(_hex(pinHash8(kPin, pin)), p['pin_hash_8b_hex'], reason: name);
      expect(
        engine.decodeOfflinePin(deviceId: id, startHourUtc: hour, pin: pin),
        (type: type, durationHours: d),
        reason: name,
      );
    }
  });

  test('vector_04: blacklist targets the PinHash_8B of vector_07', () {
    final b = v['vector_04_ble_cmd_blacklist_pin'] as Map<String, dynamic>;
    final p =
        v['vector_07_offline_pin_duration_45h_cycle_walk']
            as Map<String, dynamic>;
    expect(
      _hex(pinHash8(kPin, p['pin_code'] as String)),
      b['target_pin_hash_8b_hex'],
    );
  });

  test('vector_12: 5-record hash chain from genesis, and the tamper case', () {
    final c =
        v['vector_12_audit_log_hash_chain_5_records'] as Map<String, dynamic>;
    final rows = (c['records'] as List).cast<Map<String, dynamic>>();
    final records = _records([
      for (final r in rows) r['record_20b_hex'] as String,
    ]);
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      expect(records[i].logId, r['log_id']);
      expect(records[i].timestampUtc, r['timestamp_utc']);
      expect(records[i].eventType, r['event_type']);
      expect(records[i].resultCode, r['result_code']);
      expect(_hex(records[i].pinShortId), r['pin_short_id_hex']);
      expect(_hex(records[i].chainHash), r['chain_hash_8b_hex']);
    }

    final verifier = LogChainVerifier(
      _bytes(c['genesis_anchor_hex'] as String),
    );
    records.forEach(verifier.add);
    expect(verifier.isValid, isTrue);
    expect(_hex(records.last.chainHash), c['final_chain_hash_hex']);

    final t = c['tamper_case'] as Map<String, dynamic>;
    final index = t['tampered_record_index'] as int;
    final hexes = [for (final r in rows) r['record_20b_hex'] as String];
    hexes[index] = t['tampered_record_20b_hex'] as String;
    final tampered = LogChainVerifier(
      _bytes(c['genesis_anchor_hex'] as String),
    );
    _records(hexes).forEach(tampered.add);
    expect(tampered.isValid, t['expected_valid']);
    expect(tampered.brokenIndexes, [t['expected_failing_index']]);
  });

  // Metadata total_logs || start_idx || count || reserved, as in TV4's vector
  // and the firmware; SPEC §3.3 still says otherwise (pending team decision).
  test('vector_05: 6-record page decodes and chains from genesis', () {
    final p = v['vector_05_ble_get_logs_page_6x20b'] as Map<String, dynamic>;
    final hexes = (p['records_20b_hex'] as List).cast<String>();
    expect(hexes, hasLength(LogPage.maxRecords));
    final records = _records(hexes);
    final verifier = LogChainVerifier(genesisChainHash);
    records.forEach(verifier.add);
    expect(verifier.isValid, isTrue);
    expect(records.map((r) => r.logId), [1, 2, 3, 4, 5, 6]);

    final plaintext = _bytes(
      (p['resp_logs_page_6_records'] as Map)['plaintext_hex'] as String,
    );
    expect(plaintext.sublist(LogPage.headerSize), [
      for (final h in hexes) ..._bytes(h),
    ]);

    final flags = _bytes(
      (p['resp_logs_page_6_records'] as Map)['header_hex'] as String,
    )[2];
    final page = LogPage.fromPayload(plaintext, flags: flags);
    expect(page.totalLogs, 12);
    expect(page.startIdx, 0);
    expect(page.count, 6);
    expect(page.hasMore, isTrue);
    expect(page.records.map((r) => r.raw), records.map((r) => r.raw));
  });

  group('Mode B Encrypt-then-MAC frames', () {
    late BleFrameCodec codec;
    setUp(() {
      final h = v['vector_01_hkdf_key_derivation'] as Map<String, dynamic>;
      codec = BleFrameCodec(
        BleKeys.derive(_bytes(h['master_seed_hex'] as String), deviceId),
      );
    });

    void roundTrip(Map<String, dynamic> f, String nonceHex) {
      final header = _bytes(f['header_hex'] as String);
      final frame = codec.encryptBleFrame(
        opcode: header[1],
        flags: header[2],
        nonce: _bytes(nonceHex),
        plaintext: _bytes(f['plaintext_hex'] as String),
        iv: _bytes(f['iv_hex'] as String),
      );
      expect(_hex(frame), f['full_frame_hex']);
      final out = codec.decryptBleFrame(
        rawFrame: _bytes(f['full_frame_hex'] as String),
        nonce: _bytes(nonceHex),
      );
      expect(out.opcode, header[1]);
      expect(_hex(out.plaintext), f['plaintext_hex']);
    }

    test('vector_02: PROVISION_CONFIRM and RESP_OK under confirm_nonce', () {
      final p =
          (v['vector_02_ble_cmd_unlock_and_provisioning']
                  as Map<String, dynamic>)['provisioning']
              as Map<String, dynamic>;
      final nonce = p['confirm_nonce_hex'] as String;
      final confirm = p['cmd_provision_confirm'] as Map<String, dynamic>;
      expect(confirm['plaintext_hex'], '31304b4f'); // 0x4F4B3031 LE
      roundTrip(confirm, nonce);
      roundTrip(p['resp_ok'] as Map<String, dynamic>, nonce);
      // RESP_PROVISION_SEED carries the same seed, nonce and device_id.
      final seed = ProvisionSeed.fromPayload(
        _bytes(p['resp_provision_seed_hex'] as String).sublist(4),
      );
      expect(_hex(seed.confirmNonce), nonce);
      expect(seed.deviceId, deviceId);
    });

    test('vector_04: CMD_UNPAIR "UNPR"', () {
      final u =
          (v['vector_04_ble_cmd_blacklist_pin']
                  as Map<String, dynamic>)['cmd_unpair_sample']
              as Map<String, dynamic>;
      roundTrip(u['frame'] as Map<String, dynamic>, u['nonce_hex'] as String);
    });

    test('vector_05: CMD_GET_LOGS and the Mode B RESP_LOGS page', () {
      final g = v['vector_05_ble_get_logs_page_6x20b'] as Map<String, dynamic>;
      final nonce = g['nonce_hex'] as String;
      final req = g['cmd_get_logs'] as Map<String, dynamic>;
      final resp = g['resp_logs_page_6_records'] as Map<String, dynamic>;
      // What syncLogs sends for the first page: start_idx 0 (u16LE), max 6.
      expect(req['plaintext_hex'], _hex([0, 0, LogPage.maxRecords]));
      roundTrip(req, nonce);
      roundTrip(resp, nonce);
      final out = codec.decryptBleFrame(
        rawFrame: _bytes(resp['full_frame_hex'] as String),
        nonce: _bytes(nonce),
      );
      expect(out.opcode, BleOpcode.respLogs);
      expect(out.flags & BleFrameFlag.isResponse, isNonZero);
      final page = LogPage.fromPayload(out.plaintext, flags: out.flags);
      expect(page.hasMore, isTrue);
      expect(page.startIdx, 0);
      expect(page.totalLogs, 12);
      expect([for (final r in page.records) _hex(r.raw)], g['records_20b_hex']);
    });

    test('vector_02: 1-bit tamper and replay are rejected', () {
      final v2 =
          v['vector_02_ble_cmd_unlock_and_provisioning']
              as Map<String, dynamic>;
      final session = v2['unlock_session'] as Map<String, dynamic>;
      final good = session['cmd_unlock'] as Map<String, dynamic>;
      final nonce = _bytes(session['nonce_hex'] as String);
      roundTrip(good, session['nonce_hex'] as String);
      final neg = v2['negative_cases'] as Map<String, dynamic>;
      for (final key in [
        'tampered_ciphertext_1bit_hex',
        'tampered_tag_1bit_hex',
        'tampered_iv_1bit_hex',
        'reflected_header_flag_hex',
      ]) {
        expect(
          () => codec.decryptBleFrame(
            rawFrame: _bytes(neg[key] as String),
            nonce: nonce,
          ),
          throwsA(
            isA<BleFrameException>().having(
              (e) => e.error,
              'error',
              BleFrameError.hmacFailed,
            ),
          ),
          reason: key,
        );
      }
      expect(
        () => codec.decryptBleFrame(
          rawFrame: _bytes(good['full_frame_hex'] as String),
          nonce: _bytes(neg['replay_wrong_nonce_hex'] as String),
        ),
        throwsA(isA<BleFrameException>()),
      );
    });
  });
}
