import 'dart:typed_data';

final _pairingQr = RegExp(
  r'^chirpcanvas://pair/v1\?address=((?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2})&code=([0-9]{6})$',
);

({String address, String code})? parseAndroidBlePairingQr(String value) {
  final match = _pairingQr.firstMatch(value);
  if (match == null || match.end != value.length) return null;
  return (address: match.group(1)!.toUpperCase(), code: match.group(2)!);
}

Uint8List encodeBleUtc(DateTime time) {
  final seconds = time.millisecondsSinceEpoch ~/ 1000;
  const word = 0x100000000;
  final low = seconds % word;
  // Dart's JavaScript runtime does not implement ByteData.setInt64.
  final body = ByteData(8)
    ..setUint32(0, low, Endian.little)
    ..setInt32(4, (seconds - low) ~/ word, Endian.little);
  return body.buffer.asUint8List();
}

class BleSerialFrame {
  const BleSerialFrame(this.sequence, this.message);

  static const maximumMessageBytes = 1024;
  static const _overhead = 8;
  static const _start = 0x7e;

  final int sequence;
  final Uint8List message;

  Uint8List encode() {
    if (sequence < 0 ||
        sequence > 0xffff ||
        message.length > maximumMessageBytes) {
      throw const FormatException('UART 帧长度或序号无效');
    }
    final bytes = Uint8List(message.length + _overhead);
    final header = ByteData.sublistView(bytes);
    bytes[0] = _start;
    bytes[1] = _start;
    header.setUint16(2, message.length, Endian.little);
    header.setUint16(4, sequence, Endian.little);
    bytes.setRange(6, 6 + message.length, message);
    header.setUint16(
      bytes.length - 2,
      _crc(bytes, bytes.length - 2),
      Endian.little,
    );
    return bytes;
  }

  // CRC-16/CCITT-FALSE 对 len、seq 和消息计算，见固件 FrameParser。
  static int _crc(List<int> bytes, int end) {
    var crc = 0xffff;
    for (var index = 2; index < end; index++) {
      crc ^= bytes[index] << 8;
      for (var bit = 0; bit < 8; bit++) {
        final polynomial = (crc & 0x8000) == 0 ? 0 : 0x1021;
        crc = ((crc << 1) ^ polynomial) & 0xffff;
      }
    }
    return crc;
  }
}

/// 模组通知边界与 UART 帧边界独立，同时允许一次通知包含多个帧。
class BleSerialFrameDecoder {
  final _pending = <int>[];

  void reset() => _pending.clear();

  Iterable<BleSerialFrame> add(Uint8List notification) sync* {
    for (final byte in notification) {
      _pending.add(byte);
      while (_pending.length >= 2) {
        if (_pending[0] != BleSerialFrame._start ||
            _pending[1] != BleSerialFrame._start) {
          _pending.removeAt(0);
          continue;
        }
        if (_pending.length < 4) break;
        final length = _uint16(2);
        if (length > BleSerialFrame.maximumMessageBytes) {
          _pending.removeRange(0, 2);
          continue;
        }
        final size = length + BleSerialFrame._overhead;
        if (_pending.length < size) break;
        if (_uint16(size - 2) == BleSerialFrame._crc(_pending, size - 2)) {
          final decoded = BleSerialFrame(
            _uint16(4),
            Uint8List.fromList(_pending.sublist(6, size - 2)),
          );
          _pending.removeRange(0, size);
          yield decoded;
        } else {
          _pending.removeRange(0, 2);
        }
      }
    }
  }

  int _uint16(int offset) => _pending[offset] | (_pending[offset + 1] << 8);
}
