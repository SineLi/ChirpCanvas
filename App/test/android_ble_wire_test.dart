import 'dart:typed_data';

import 'package:chirpcanvas/android_ble_wire.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('encodes UTC as two little-endian words on native and Web', () {
    final rollover = DateTime.fromMillisecondsSinceEpoch(4294967297000);
    expect(encodeBleUtc(rollover), [1, 0, 0, 0, 1, 0, 0, 0]);
    final beforeEpoch = DateTime.fromMillisecondsSinceEpoch(-1000);
    expect(encodeBleUtc(beforeEpoch), List<int>.filled(8, 255));
  });

  final message = Uint8List.fromList([1, 0, 2, 0]);
  final frame = BleSerialFrame(0x1234, message);
  final fixture = Uint8List.fromList([
    0x7e,
    0x7e,
    4,
    0,
    0x34,
    0x12,
    1,
    0,
    2,
    0,
    0x71,
    0x47,
  ]);

  test('uses the firmware frame layout and CRC', () {
    expect(frame.encode(), fixture);
  });

  test(
    'reassembles arbitrary splits, skips noise, and accepts adjacent frames',
    () {
      for (var split = 0; split < fixture.length; split++) {
        final decoder = BleSerialFrameDecoder();
        expect(
          decoder.add(Uint8List.fromList([9, 0x7e, 1, ...fixture.take(split)])),
          isEmpty,
        );
        final frames = decoder
            .add(Uint8List.fromList([...fixture.skip(split), ...fixture]))
            .toList();
        expect(frames.map((decoded) => decoded.sequence), [0x1234, 0x1234]);
        expect(frames.map((decoded) => decoded.message), [message, message]);
      }
    },
  );

  test(
    'rejects corrupt and oversize headers and clears a partial frame on disconnect',
    () {
      final decoder = BleSerialFrameDecoder();
      final corrupt = frame.encode()..[11] = 0;
      final invalid = [0x7e, 0x7e, 1, 4, ...corrupt];
      expect(decoder.add(Uint8List.fromList(invalid)), isEmpty);
      expect(decoder.add(Uint8List.sublistView(fixture, 0, 6)), isEmpty);
      decoder.reset();
      expect(decoder.add(Uint8List.sublistView(fixture, 6)), isEmpty);
      final decoded = decoder.add(fixture).single;
      expect(decoded.message, message);
    },
  );
}
