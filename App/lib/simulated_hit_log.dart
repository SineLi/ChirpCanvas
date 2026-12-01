import 'dart:math' as math;
import 'dart:typed_data';

import 'hit_log_block.dart';
import 'hit_log_protocol.dart';

class SimulatedHitLogLinkLost implements Exception {
  const SimulatedHitLogLinkLost();
}

/// 无板时模拟同一消息边界。每页受字节数限制，测试也可设更小的块数制造分页。
class SimulatedHitLog {
  SimulatedHitLog({
    required this.generation,
    required Iterable<HitLogBlock> blocks,
    this.maxBlocksPerPage = 8,
    this.isAuthorized,
    this.latency = Duration.zero,
  }) : blocks = blocks.toList();

  static const protocolVersion = 2;
  static const capabilities = 0x00000004;
  BigInt generation;
  List<HitLogBlock> blocks;
  final int maxBlocksPerPage;
  final bool Function()? isAuthorized;
  final Duration latency;
  bool connected = true;
  bool available = true;

  HitLogBounds get bounds => HitLogBounds(
    generation,
    blocks.firstOrNull?.sequence ?? 0,
    blocks.lastOrNull?.sequence ?? 0,
  );

  Future<Uint8List> exchange(Uint8List requestBytes) async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    if (!connected) throw const SimulatedHitLogLinkLost();
    final request = HitLogWire.decodeMessage(requestBytes);

    Uint8List respond(HitLogStatus status, [Uint8List? body]) =>
        HitLogWire.encodeMessage(
          HitLogMessage(
            request.requestId,
            request.type,
            status,
            body ?? Uint8List(0),
          ),
        );

    if (request.status != HitLogStatus.ok) {
      return respond(HitLogStatus.badRequest);
    }
    if (isAuthorized?.call() == false) {
      return respond(HitLogStatus.unauthorized);
    }
    if (!available) return respond(HitLogStatus.unavailable);
    if (request.type == HitLogMessageType.getBounds) {
      return request.body.isEmpty
          ? respond(HitLogStatus.ok, HitLogWire.encodeBounds(bounds))
          : respond(HitLogStatus.badRequest);
    }
    try {
      final pageRequest = HitLogWire.decodePageRequest(request.body);
      final result = _readPage(pageRequest);
      return respond(result.status, HitLogWire.encodePage(result.page));
    } on FormatException {
      return respond(HitLogStatus.badRequest);
    }
  }

  HitLogPageResult _readPage(HitLogPageRequest request) {
    final current = bounds;
    final emptyPage = HitLogPage(current, 0, const []);
    if (request.generation != generation) {
      return HitLogPageResult(HitLogStatus.reset, emptyPage);
    }
    if (!current.isEmpty && request.fromSequence < current.oldestSequence) {
      return HitLogPageResult(HitLogStatus.expired, emptyPage);
    }
    final matches = blocks
        .where((block) => request.includes(block.sequence))
        .toList();
    if (request.direction == HitLogDirection.descending) {
      matches.setAll(0, matches.reversed.toList());
    }

    final page = <HitLogBlock>[];
    var next = 0;
    for (final (index, block) in matches.indexed) {
      final candidateNext = index + 1 == matches.length
          ? 0
          : matches[index + 1].sequence;
      final candidate = HitLogPage(current, candidateNext, [...page, block]);
      if (page.length == maxBlocksPerPage ||
          HitLogWire.encodePage(candidate).length + 4 >
              HitLogWire.maximumMessageBytes) {
        next = block.sequence;
        break;
      }
      page.add(block);
    }
    return HitLogPageResult(HitLogStatus.ok, HitLogPage(current, next, page));
  }
}

// 同一块序号的样例跨次启动保持一致，避免模拟客户端重启后误判为真机改写日志。
List<HitLogBlock> simulatedRecentBlocks(DateTime now) {
  final epoch = DateTime.utc(2026);
  const intervalHours = 4;
  final fullySampled = now.toUtc().subtract(const Duration(seconds: 6));
  if (fullySampled.isBefore(epoch)) return const [];
  final current = fullySampled.difference(epoch).inHours ~/ intervalHours;
  const demoSpecies = [14, 211, 212, 255];
  return [
    for (var index = math.max(0, current - 41); index <= current; index++)
      makeSimulatedBlock(
        sequence: index + 1,
        baseUtc: epoch.add(Duration(hours: index * intervalHours)),
        species: demoSpecies[index % demoSpecies.length],
      ),
  ];
}

/// 生成三个确认命中窗作为可重放模拟样例。
HitLogBlock makeSimulatedBlock({
  required int sequence,
  required DateTime? baseUtc,
  required int species,
}) {
  final bytes = Uint8List(38);
  final data = ByteData.sublistView(bytes);
  bytes[0] = 1;
  bytes[1] = baseUtc == null ? 0 : 1;
  data.setUint32(2, sequence, Endian.little);
  final utc = BigInt.from(baseUtc?.millisecondsSinceEpoch ?? 0);
  for (var index = 0; index < 8; index++) {
    bytes[6 + index] = (utc >> (index * 8)).toUnsigned(8).toInt();
  }
  data.setUint16(14, 3000, Endian.little);
  data.setUint16(16, 3000, Endian.little);
  data.setUint16(18, 1, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint16(24, 3, Endian.little);
  bytes.setAll(26, [
    0,
    1,
    species,
    0xb8,
    0x17,
    1,
    species,
    0xf0,
    0x2e,
    2,
    7,
    species,
  ]);
  if (species == 7) bytes.setRange(36, 38, [7, 42]);
  if (species < 7) bytes.setRange(36, 38, [species, 7]);
  return HitLogBlock.decode(bytes);
}
