import 'dart:math' as math;
import 'dart:typed_data';

import 'hit_log_block.dart';

enum FrameLogSupport { none, legacySummaries, hitWindows }

/// 逐窗读取须由 GetDeviceInfo 显式声明。V1 旧摘要继续走消息 11。
FrameLogSupport frameLogSupport(int protocolVersion, int capabilities) {
  if (protocolVersion >= 2 && capabilities & 0x00000004 != 0) {
    return FrameLogSupport.hitWindows;
  }
  if (capabilities & 0x00000001 != 0) return FrameLogSupport.legacySummaries;
  return FrameLogSupport.none;
}

enum HitLogMessageType {
  getBounds(12),
  readPage(13);

  const HitLogMessageType(this.wireCode);
  final int wireCode;
}

enum HitLogStatus {
  ok(0),
  badRequest(1),
  unauthorized(2),
  resetPending(6),
  expired(7),
  reset(8),
  unavailable(9);

  const HitLogStatus(this.wireCode);
  final int wireCode;
}

enum HitLogDirection { ascending, descending }

class HitLogBounds {
  const HitLogBounds(this.generation, this.oldestSequence, this.newestSequence);

  // 固件给的是不透明 fixed64。用 BigInt 让 Web 也能保留每一位。
  final BigInt generation;
  final int oldestSequence;
  final int newestSequence;
  bool get isEmpty => newestSequence == 0;
}

class HitLogPageRequest {
  const HitLogPageRequest({
    required this.generation,
    required this.fromSequence,
    required this.toSequence,
    required this.direction,
  });

  final BigInt generation;
  final int fromSequence;
  final int toSequence;
  final HitLogDirection direction;

  bool includes(int sequence) => switch (direction) {
    HitLogDirection.ascending =>
      sequence >= fromSequence && sequence <= toSequence,
    HitLogDirection.descending =>
      sequence <= fromSequence && sequence >= toSequence,
  };
}

class HitLogPage {
  const HitLogPage(this.bounds, this.nextSequence, this.blocks);

  final HitLogBounds bounds;
  final int nextSequence;
  final List<HitLogBlock> blocks;
}

class HitLogPageResult {
  const HitLogPageResult(this.status, this.page);

  final HitLogStatus status;
  final HitLogPage page;
}

class HitLogProtocolFailure implements Exception {
  const HitLogProtocolFailure(this.status);
  final HitLogStatus status;
}

/// 应用消息层，承载只需提供一次请求应答。GATT、分片和实际超时由后续承载负责。
class HitLogProtocolClient {
  HitLogProtocolClient(this.exchange);

  final Future<Uint8List> Function(Uint8List message) exchange;
  int _requestId = 0;

  Future<HitLogBounds> getBounds() async {
    final response = await _send(HitLogMessageType.getBounds, Uint8List(0));
    if (response.status != HitLogStatus.ok) {
      throw HitLogProtocolFailure(response.status);
    }
    return HitLogWire.decodeBounds(response.body);
  }

  Future<HitLogPageResult> readPage(HitLogPageRequest request) async {
    final response = await _send(
      HitLogMessageType.readPage,
      HitLogWire.encodePageRequest(request),
    );
    final status = response.status;
    if (status != HitLogStatus.ok &&
        status != HitLogStatus.expired &&
        status != HitLogStatus.reset) {
      throw HitLogProtocolFailure(status);
    }
    final page = HitLogWire.decodePage(response.body);
    _checkPage(request, status, page);
    return HitLogPageResult(status, page);
  }

  // 页中块与续读位置都影响落盘。先验证整页，避免把游标移过未收到的块。
  void _checkPage(
    HitLogPageRequest request,
    HitLogStatus status,
    HitLogPage page,
  ) {
    final bounds = page.bounds;
    final sameGeneration = bounds.generation == request.generation;
    if (sameGeneration == (status == HitLogStatus.reset)) {
      throw const FormatException('日志世代与响应状态不一致');
    }
    if (status != HitLogStatus.ok) {
      if (page.nextSequence != 0 || page.blocks.isNotEmpty) {
        throw const FormatException('恢复状态应只返回日志边界');
      }
      if (status == HitLogStatus.expired &&
          (bounds.isEmpty || request.fromSequence >= bounds.oldestSequence)) {
        throw const FormatException('日志过期状态与边界不一致');
      }
      return;
    }

    if (!bounds.isEmpty && request.fromSequence < bounds.oldestSequence) {
      throw const FormatException('读页起点已被覆盖，设备应返回过期状态');
    }
    final ascending = request.direction == HitLogDirection.ascending;
    final step = ascending ? 1 : -1;
    final low = math.max(
      bounds.oldestSequence,
      ascending ? request.fromSequence : request.toSequence,
    );
    final high = math.min(
      bounds.newestSequence,
      ascending ? request.toSequence : request.fromSequence,
    );
    if (low > high) {
      if (page.blocks.isNotEmpty || page.nextSequence != 0) {
        throw const FormatException('范围为空时只能返回空页');
      }
      return;
    }

    // 块提交时连续分配序号，滚动保留从最旧端淘汰。只有覆盖了有限范围的
    // 最后一块才能返回零游标，否则 App 可能把缺页误记成已同步。
    var expected = ascending ? low : high;
    for (final block in page.blocks) {
      if (block.sequence != expected || expected < low || expected > high) {
        throw const FormatException('响应的块序号缺失、越界或顺序错误');
      }
      expected += step;
    }
    final next = expected < low || expected > high ? 0 : expected;
    if (page.blocks.isEmpty || page.nextSequence != next) {
      throw const FormatException('响应续读游标无效或有缺失块');
    }
  }

  Future<HitLogMessage> _send(HitLogMessageType type, Uint8List body) async {
    _requestId = (_requestId + 1) % 65536;
    final id = _requestId;
    final request = HitLogMessage(id, type, HitLogStatus.ok, body);
    final response = HitLogWire.decodeMessage(
      await exchange(HitLogWire.encodeMessage(request)),
    );
    if (response.requestId != id || response.type != type) {
      throw const FormatException('日志响应与请求不匹配');
    }
    return response;
  }
}

class HitLogMessage {
  const HitLogMessage(this.requestId, this.type, this.status, this.body);

  final int requestId;
  final HitLogMessageType type;
  final HitLogStatus status;
  final Uint8List body;
}

/// 字段号和状态值见本地《首版固件需求》§6.1。这里仅处理 V2 的两种日志消息。
abstract final class HitLogWire {
  static const maximumMessageBytes = 1024;
  static final _maximumGeneration = (BigInt.one << 64) - BigInt.one;

  static Uint8List encodeMessage(HitLogMessage message) {
    if (message.requestId < 0 ||
        message.requestId > 0xffff ||
        message.body.length + 4 > maximumMessageBytes) {
      throw const FormatException('日志消息超出主机联调边界');
    }
    return Uint8List.fromList([
      message.requestId % 256,
      message.requestId ~/ 256,
      message.type.wireCode,
      message.status.wireCode,
      ...message.body,
    ]);
  }

  static HitLogMessage decodeMessage(Uint8List encoded) {
    if (encoded.length < 4 || encoded.length > maximumMessageBytes) {
      throw const FormatException('日志消息长度超出主机联调边界');
    }
    final requestId = encoded[0] + encoded[1] * 256;
    final type = HitLogMessageType.values
        .where((type) => type.wireCode == encoded[2])
        .firstOrNull;
    final status = HitLogStatus.values
        .where((status) => status.wireCode == encoded[3])
        .firstOrNull;
    if (type == null || status == null) {
      throw const FormatException('日志消息类型或状态未知');
    }
    return HitLogMessage(
      requestId,
      type,
      status,
      Uint8List.sublistView(encoded, 4),
    );
  }

  static Uint8List encodeBounds(HitLogBounds bounds) =>
      _writeBounds(bounds).takeBytes();

  static HitLogBounds decodeBounds(Uint8List body) =>
      _readPage(body, boundsOnly: true).bounds;

  static Uint8List encodePageRequest(HitLogPageRequest request) {
    _checkRange(request);
    final writer = _ProtoWriter()
      ..fixed64(1, request.generation)
      ..uint32(2, request.fromSequence)
      ..uint32(3, request.toSequence)
      ..uint32(4, request.direction.index);
    return writer.takeBytes();
  }

  static HitLogPageRequest decodePageRequest(Uint8List body) {
    final reader = _ProtoReader(body);
    var generation = BigInt.zero;
    var from = 0;
    var to = 0;
    var direction = 0;
    while (reader.nextField()) {
      switch (reader.field) {
        case 1:
          generation = reader.fixed64();
        case 2:
          from = reader.uint32();
        case 3:
          to = reader.uint32();
        case 4:
          direction = reader.uint32();
        default:
          reader.skip();
      }
    }
    if (direction >= HitLogDirection.values.length) {
      throw const FormatException('逐窗读页方向无效');
    }
    final request = HitLogPageRequest(
      generation: generation,
      fromSequence: from,
      toSequence: to,
      direction: HitLogDirection.values[direction],
    );
    _checkRange(request);
    return request;
  }

  static Uint8List encodePage(HitLogPage page) {
    final writer = _writeBounds(page.bounds)..uint32(4, page.nextSequence);
    for (final block in page.blocks) {
      writer.bytes(5, block.bytes);
    }
    return writer.takeBytes();
  }

  static HitLogPage decodePage(Uint8List body) => _readPage(body);

  static HitLogPage _readPage(Uint8List body, {bool boundsOnly = false}) {
    final reader = _ProtoReader(body);
    var generation = BigInt.zero;
    var oldest = 0;
    var newest = 0;
    var next = 0;
    final blocks = <HitLogBlock>[];
    while (reader.nextField()) {
      switch (reader.field) {
        case 1:
          generation = reader.fixed64();
        case 2:
          oldest = reader.uint32();
        case 3:
          newest = reader.uint32();
        case 4 when !boundsOnly:
          next = reader.uint32();
        case 5 when !boundsOnly:
          blocks.add(HitLogBlock.decode(reader.bytes()));
        default:
          reader.skip();
      }
    }
    final bounds = HitLogBounds(generation, oldest, newest);
    _checkBounds(bounds);
    return HitLogPage(bounds, next, List.unmodifiable(blocks));
  }

  static _ProtoWriter _writeBounds(HitLogBounds bounds) {
    _checkBounds(bounds);
    return _ProtoWriter()
      ..fixed64(1, bounds.generation)
      ..uint32(2, bounds.oldestSequence)
      ..uint32(3, bounds.newestSequence);
  }

  static void _checkBounds(HitLogBounds bounds) {
    _checkGeneration(bounds.generation);
    final oldest = bounds.oldestSequence;
    final newest = bounds.newestSequence;
    if ((oldest == 0) != (newest == 0) ||
        oldest < 0 ||
        oldest > newest ||
        newest > hitLogMaximumSequence) {
      throw const FormatException('日志范围无效');
    }
  }

  static void _checkRange(HitLogPageRequest request) {
    _checkGeneration(request.generation);
    if (request.fromSequence <= 0 ||
        request.toSequence <= 0 ||
        request.fromSequence > hitLogMaximumSequence ||
        request.toSequence > hitLogMaximumSequence ||
        !request.includes(request.fromSequence)) {
      throw const FormatException('逐窗读页范围无效');
    }
  }

  static void _checkGeneration(BigInt generation) {
    // 固件从世代 1 开始；Protobuf 缺字段会读成 0，须在建立游标前拒绝。
    if (generation <= BigInt.zero || generation > _maximumGeneration) {
      throw const FormatException('日志世代超出 fixed64 范围');
    }
  }
}

class _ProtoWriter {
  final _body = BytesBuilder();

  Uint8List takeBytes() => _body.takeBytes();

  void fixed64(int field, BigInt value) {
    if (value == BigInt.zero) return;
    _varint(field * 8 + 1);
    for (var index = 0; index < 8; index++) {
      _body.addByte((value >> (8 * index)).toUnsigned(8).toInt());
    }
  }

  void uint32(int field, int value) {
    if (value == 0) return;
    if (value < 0 || value > hitLogMaximumSequence) {
      throw const FormatException('Protobuf uint32 超出范围');
    }
    _varint(field * 8);
    _varint(value);
  }

  void bytes(int field, Uint8List value) {
    _varint(field * 8 + 2);
    _varint(value.length);
    _body.add(value);
  }

  void _varint(int value) {
    while (value >= 128) {
      _body.addByte(value % 128 + 128);
      value ~/= 128;
    }
    _body.addByte(value);
  }
}

class _ProtoReader {
  _ProtoReader(this._body);

  final Uint8List _body;
  int _position = 0;
  int field = 0;
  int _wireType = 0;
  static final _maxUint32 = BigInt.from(hitLogMaximumSequence);

  bool nextField() {
    if (_position == _body.length) return false;
    final key = _varint();
    if (key < BigInt.from(8) || key > _maxUint32) {
      throw const FormatException('Protobuf 字段号无效');
    }
    field = key.toInt() ~/ 8;
    _wireType = key.toInt() % 8;
    return true;
  }

  int uint32() {
    _expectWireType(0);
    final value = _varint();
    if (value > _maxUint32) throw const FormatException('Protobuf uint32 超出范围');
    return value.toInt();
  }

  BigInt fixed64() {
    _expectWireType(1);
    final data = _readBytes(8);
    var value = BigInt.zero;
    for (var index = 0; index < data.length; index++) {
      value |= BigInt.from(data[index]) << (8 * index);
    }
    return value;
  }

  Uint8List bytes() {
    _expectWireType(2);
    final length = _varint();
    if (length > BigInt.from(_body.length - _position)) {
      throw const FormatException('Protobuf 字段长度无效');
    }
    return _readBytes(length.toInt());
  }

  void skip() {
    switch (_wireType) {
      case 0:
        _varint();
      case 1:
        _readBytes(8);
      case 2:
        bytes();
      case 5:
        _readBytes(4);
      default:
        throw const FormatException('Protobuf 字段类型无效');
    }
  }

  BigInt _varint() {
    var value = BigInt.zero;
    for (var index = 0; index < 10 && _position < _body.length; index++) {
      final byte = _body[_position++];
      if (index == 9 && byte > 1) break;
      value |= BigInt.from(byte & 0x7f) << (7 * index);
      if (byte < 128) return value;
    }
    throw const FormatException('Protobuf varint 无效或提前结束');
  }

  void _expectWireType(int expected) {
    if (_wireType != expected) {
      throw const FormatException('Protobuf 字段类型与合同不符');
    }
  }

  Uint8List _readBytes(int length) {
    final start = _position;
    if (length > _body.length - start) {
      throw const FormatException('Protobuf 字段提前结束');
    }
    _position += length;
    return Uint8List.sublistView(_body, start, _position);
  }
}
