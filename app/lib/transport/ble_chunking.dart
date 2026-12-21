import 'dart:typed_data';

import 'ble_config.dart';

/// 2-byte fallback chunking (SPEC §3.1), as the firmware does it in
/// `tx_send_frame` and `sl_ble_on_rx_chunk` (`sl_ble_proto.c`): a frame
/// that does not fit one ATT packet (`MTU - 3`) is cut into slices of
/// `MTU - 5` bytes, each sent as `ChunkIdx[1B] || TotalChunks[1B] || slice`.
abstract final class BleChunking {
  /// ATT notification / write overhead: opcode 1B + handle 2B.
  static const attOverhead = 3;
  static const subheaderSize = 2;
  static const maxChunks = 255;

  /// The packets to write for [frame] at [mtu]: the frame itself when it
  /// fits, otherwise its chunks.
  static List<Uint8List> split(Uint8List frame, int mtu) {
    if (frame.isEmpty) throw ArgumentError.value(frame, 'frame', 'empty');
    final effMtu = mtu >= 6 ? mtu : 23;
    if (effMtu >= frame.length + attOverhead) return [frame];
    final slice = effMtu - attOverhead - subheaderSize;
    final total = (frame.length + slice - 1) ~/ slice;
    if (total > maxChunks) {
      throw ArgumentError.value(frame.length, 'frame', 'too many chunks');
    }
    return [
      for (var i = 0; i < total; i++)
        Uint8List.fromList([
          i,
          total,
          ...frame.sublist(i * slice, ((i + 1) * slice).clamp(0, frame.length)),
        ]),
    ];
  }
}

/// Rebuilds reply frames from `TX_RESP` notifications. Like the firmware's
/// RX side, a packet starts a chunked frame only below [BleConfig.noChunkMtu]
/// and when it reads `00 TotalChunks(>=2)`; a whole frame always starts
/// with the version byte `0x01`, so the two never mix.
final class BleFrameReassembler {
  BleFrameReassembler({this.maxFrameSize = 256});

  final int maxFrameSize;
  final _buffer = BytesBuilder(copy: true);
  int _expected = 0;
  int _total = 0;

  bool get inProgress => _total != 0;

  /// Feeds one notification. Returns the complete frame, or null while
  /// more chunks are due. Throws [FormatException] (and starts over) on an
  /// out-of-order, inconsistent or oversized chunk.
  Uint8List? add(List<int> packet, {required int mtu}) {
    if (packet.isEmpty) throw const FormatException('Empty BLE packet');
    final starts =
        mtu < BleConfig.noChunkMtu &&
        packet.length >= 3 &&
        packet[0] == 0 &&
        packet[1] >= 2;
    if (!inProgress && !starts) return Uint8List.fromList(packet);
    if (packet.length <= BleChunking.subheaderSize) {
      _fail('Chunk without data');
    }
    if (!inProgress) {
      _total = packet[1];
      _expected = 0;
    }
    if (packet[0] != _expected || packet[1] != _total) {
      _fail('Chunk ${packet[0]}/${packet[1]} out of order');
    }
    _buffer.add(packet.sublist(BleChunking.subheaderSize));
    if (_buffer.length > maxFrameSize) _fail('Chunked frame too long');
    _expected++;
    if (_expected < _total) return null;
    final frame = _buffer.takeBytes();
    reset();
    return frame;
  }

  /// Drops a partial frame (e.g. after the 3 s chunk timeout).
  void reset() {
    _buffer.clear();
    _expected = 0;
    _total = 0;
  }

  Never _fail(String message) {
    reset();
    throw FormatException(message);
  }
}
