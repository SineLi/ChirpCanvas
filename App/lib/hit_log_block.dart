import 'dart:typed_data';

/// 一条命中窗的相对结束时刻和冻结部署编号。来源见本地《逐窗块格式 V1》。
class HitWindow {
  const HitWindow(this.offsetMilliseconds, this.speciesIds);

  final int offsetMilliseconds;
  final List<int> speciesIds;
}

const hitLogMaximumBlockBytes = 768;
const hitLogMaximumSequence = 0xffffffff;
const _headerBytes = 26;

/// 保留原始编码和版本，便于整页落盘及日后按新的展示规则重新聚合。
class HitLogBlock {
  const HitLogBlock._({
    required this.bytes,
    required this.sequence,
    required this.utcTrusted,
    required this.baseUtcMilliseconds,
    required this.windowMilliseconds,
    required this.hopMilliseconds,
    required this.modelVersion,
    required this.catalogVersion,
    required this.rulesVersion,
    required this.windows,
  });

  final Uint8List bytes;
  final int sequence;
  final bool utcTrusted;
  final BigInt baseUtcMilliseconds;
  final int windowMilliseconds;
  final int hopMilliseconds;
  final int modelVersion;
  final int catalogVersion;
  final int rulesVersion;
  final List<HitWindow> windows;

  factory HitLogBlock.decode(Uint8List encoded) {
    if (encoded.length < _headerBytes ||
        encoded.length > hitLogMaximumBlockBytes) {
      throw const FormatException('逐窗块长度超出 V1 范围');
    }
    final reader = _BlockReader(encoded);
    final formatVersion = reader.readByte();
    final flags = reader.readByte();
    if (formatVersion != 1 || flags > 1) {
      throw const FormatException('逐窗块版本或标志无效');
    }
    final sequence = reader.readLittleEndian(4).toInt();
    final baseUtc = reader.readLittleEndian(8);
    final utcTrusted = flags == 1;
    final windowMilliseconds = reader.readLittleEndian(2).toInt();
    final hopMilliseconds = reader.readLittleEndian(2).toInt();
    final modelVersion = reader.readLittleEndian(2).toInt();
    final catalogVersion = reader.readLittleEndian(2).toInt();
    final rulesVersion = reader.readLittleEndian(2).toInt();
    final count = reader.readLittleEndian(2).toInt();
    if (sequence == 0 ||
        (!utcTrusted && baseUtc != BigInt.zero) ||
        windowMilliseconds == 0 ||
        hopMilliseconds == 0 ||
        modelVersion == 0 ||
        catalogVersion == 0 ||
        rulesVersion == 0 ||
        count == 0 ||
        count * 3 > reader.remaining) {
      throw const FormatException('逐窗块头字段无效');
    }

    final windows = <HitWindow>[];
    var previousOffset = -1;
    for (var index = 0; index < count; index++) {
      final offset = reader.readLeb128(hitLogMaximumSequence);
      final count = reader.readLeb128(256);
      if (offset <= previousOffset ||
          (index == 0 && offset != 0) ||
          count == 0) {
        throw const FormatException('逐窗偏移或鸟种数无效');
      }
      windows.add(HitWindow(offset, reader.readSpecies(count)));
      previousOffset = offset;
    }
    if (reader.remaining != 0) {
      throw const FormatException('逐窗块有多余字节');
    }
    return HitLogBlock._(
      bytes: Uint8List.fromList(encoded).asUnmodifiableView(),
      sequence: sequence,
      utcTrusted: utcTrusted,
      baseUtcMilliseconds: baseUtc,
      windowMilliseconds: windowMilliseconds,
      hopMilliseconds: hopMilliseconds,
      modelVersion: modelVersion,
      catalogVersion: catalogVersion,
      rulesVersion: rulesVersion,
      windows: List.unmodifiable(windows),
    );
  }
}

class _BlockReader {
  _BlockReader(this.bytes);

  final Uint8List bytes;
  int _position = 0;
  int get remaining => bytes.length - _position;

  int readByte() {
    if (remaining == 0) throw const FormatException('逐窗块提前结束');
    return bytes[_position++];
  }

  BigInt readLittleEndian(int length) {
    var result = BigInt.zero;
    for (var index = 0; index < length; index++) {
      result |= BigInt.from(readByte()) << (8 * index);
    }
    return result;
  }

  // 偏移是 u32。用乘法拼接七位组，避免 Web 的位运算把最高位当作符号位。
  int readLeb128(int maximum) {
    var value = 0;
    var multiplier = 1;
    while (multiplier <= maximum) {
      final byte = readByte();
      final digit = byte & 0x7f;
      value += digit * multiplier;
      if (value > maximum) break;
      if (byte < 0x80) {
        if (digit == 0 && multiplier != 1) break;
        return value;
      }
      multiplier *= 128;
    }
    throw const FormatException('逐窗块使用了无效的 LEB128');
  }

  List<int> readSpecies(int length) {
    final ids = <int>[];
    var previous = -1;
    for (var index = 0; index < length; index++) {
      final id = readByte();
      if (id <= previous) throw const FormatException('鸟种 ID 须升序去重');
      ids.add(id);
      previous = id;
    }
    return List.unmodifiable(ids);
  }
}
