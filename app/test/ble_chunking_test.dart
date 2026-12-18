import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_lock_owner/transport/ble_chunking.dart';
import 'package:smart_lock_owner/transport/ble_config.dart';

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final v6 =
      (jsonDecode(
            File('../tests/vectors/crypto_vectors_v1.json').readAsStringSync(),
          ) as Map<String, dynamic>)['vector_06_ble_fallback_chunking_mtu23']
          as Map<String, dynamic>;
  final mtu = v6['mtu'] as int;
  final frame = _bytes(v6['reassembled_frame_hex'] as String);
  final chunks = [
    for (final c in v6['chunks_hex'] as List) _bytes(c as String),
  ];

  group('vector_06 fallback chunking at MTU 23', () {
    test('split gives the 10 chunks byte for byte', () {
      final out = BleChunking.split(frame, mtu);
      expect(out.length, v6['chunk_count']);
      expect(out.map(_hex).toList(), v6['chunks_hex']);
      for (final c in out.take(out.length - 1)) {
        expect(c.length - 2, v6['max_slice_bytes']);
      }
    });

    test('reassembler rebuilds the 164-byte frame', () {
      final r = BleFrameReassembler();
      for (final c in chunks.take(chunks.length - 1)) {
        expect(r.add(c, mtu: mtu), isNull);
        expect(r.inProgress, isTrue);
      }
      final out = r.add(chunks.last, mtu: mtu);
      expect(_hex(out!), v6['reassembled_frame_hex']);
      expect(out.length, 164);
      expect(r.inProgress, isFalse);
    });

    test('split then reassemble round-trips at several MTUs', () {
      for (final m in [23, 30, 64, 100, 184]) {
        final r = BleFrameReassembler();
        Uint8List? out;
        for (final c in BleChunking.split(frame, m)) {
          out = r.add(c, mtu: m);
        }
        expect(out, frame, reason: 'MTU $m');
      }
    });

    test('a missing or repeated chunk is rejected and the buffer reset', () {
      final r = BleFrameReassembler();
      r.add(chunks[0], mtu: mtu);
      expect(() => r.add(chunks[2], mtu: mtu), throwsFormatException);
      expect(r.inProgress, isFalse);

      r.add(chunks[0], mtu: mtu);
      expect(() => r.add(chunks[0], mtu: mtu), throwsFormatException);
      expect(r.inProgress, isFalse);
    });
  });

  test('a frame that fits one packet is sent and read as is', () {
    final hello = Uint8List.fromList([0x01, 0x10, 0x00, 0x00]);
    expect(BleChunking.split(hello, mtu), [hello]);
    expect(BleChunking.split(frame, BleConfig.requestedMtu), [frame]);
    expect(BleFrameReassembler().add(hello, mtu: mtu), hello);
    // At MTU >= 185 nothing is treated as a chunk.
    expect(
      BleFrameReassembler().add(chunks[0], mtu: BleConfig.noChunkMtu),
      chunks[0],
    );
  });
}
