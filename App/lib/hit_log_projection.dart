import 'bird_catalog.dart';
import 'detection.dart';
import 'hit_log_store.dart';

/// 将同一鸟种相邻的命中窗合成一个点。两分钟是显示初值，原始窗口保存在缓存中。
DetectionLog projectHitLog(
  StoredHitLog log, {
  Duration maximumEventDuration = const Duration(minutes: 2),
}) {
  if (maximumEventDuration <= Duration.zero) {
    throw ArgumentError.value(maximumEventDuration, 'maximumEventDuration');
  }
  final limit = maximumEventDuration.inMilliseconds;
  const latestDateTime = 8640000000000000;
  final maximumUtc = BigInt.from(latestDateTime);
  final ordered = log.blocks.toList()
    ..sort((a, b) {
      final byGeneration = a.generation.compareTo(b.generation);
      return byGeneration != 0
          ? byGeneration
          : a.block.sequence.compareTo(b.block.sequence);
    });

  final events = <Detection>[];
  final active = <BirdSpecies, _Event>{};
  StoredHitLogBlock? previous;
  BigInt? lastUtc;
  for (final stored in ordered) {
    final block = stored.block;
    if (!_canJoinBlocks(previous, stored) ||
        (lastUtc != null && block.baseUtcMilliseconds <= lastUtc)) {
      events.addAll(
        active.values.map((event) => event.toDetection(log.generation)),
      );
      active.clear();
    }
    previous = stored;
    lastUtc = null;
    for (final (index, window) in block.windows.indexed) {
      final utc =
          block.baseUtcMilliseconds + BigInt.from(window.offsetMilliseconds);
      final trusted = block.utcTrusted && utc <= maximumUtc;
      final end = trusted
          ? DateTime.fromMillisecondsSinceEpoch(
              utc.toInt(),
              isUtc: true,
            ).toLocal()
          : null;
      final instant = trusted ? utc.toInt() : window.offsetMilliseconds;
      lastUtc = trusted ? utc : null;
      final distinctSpecies = {
        for (final id in window.speciesIds) deploymentSpecies[id],
      };
      for (final species in distinctSpecies) {
        final existing = active[species];
        if (existing != null) {
          if (existing.canJoin(instant, end, block.hopMilliseconds, limit)) {
            existing.add(instant, end);
            continue;
          }
          events.add(existing.toDetection(log.generation));
        }
        // 每块最多 247 窗，窗索引与鸟种编号分别用 8 位。
        final sequence =
            (block.sequence * 256 + index) * 256 + species.deploymentIndex;
        active[species] = _Event(
          stored.generation,
          sequence,
          species,
          instant,
          end,
        );
      }
    }
  }
  events.addAll(
    active.values.map((event) => event.toDetection(log.generation)),
  );
  return DetectionLog(events);
}

bool _canJoinBlocks(StoredHitLogBlock? previous, StoredHitLogBlock current) {
  if (previous == null || previous.generation != current.generation) {
    return false;
  }
  final a = previous.block;
  final b = current.block;
  // 失去 UTC 锚点后，只在同一块内使用相对时刻。跨配置、缺块也从新事件开始。
  return b.utcTrusted &&
      a.utcTrusted &&
      b.sequence == a.sequence + 1 &&
      a.hopMilliseconds == b.hopMilliseconds &&
      a.windowMilliseconds == b.windowMilliseconds &&
      a.modelVersion == b.modelVersion &&
      a.catalogVersion == b.catalogVersion &&
      a.rulesVersion == b.rulesVersion;
}

class _Event {
  _Event(
    this.generation,
    this.sequence,
    this.species,
    this.start,
    this.firstEnd,
  ) : last = start,
      lastEnd = firstEnd;

  final BigInt generation;
  final int sequence;
  final BirdSpecies species;
  final int start;
  final DateTime? firstEnd;
  int last;
  DateTime? lastEnd;
  int count = 1;

  bool canJoin(int instant, DateTime? end, int hop, int limit) =>
      (firstEnd == null) == (end == null) &&
      (end == null || _sameDay(firstEnd!, end)) &&
      instant > last &&
      // 整毫秒时间戳的取整可能让相邻窗多出 1 ms。
      instant - last <= hop + 1 &&
      instant - start <= limit;

  void add(int instant, DateTime? end) {
    last = instant;
    lastEnd = end;
    count++;
  }

  Detection toDetection(BigInt? currentGeneration) => Detection(
    eventSeq: sequence,
    bird: species,
    time: firstEnd ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    endedAt: lastEnd,
    hitCount: count,
    timeValid: firstEnd != null,
    logGeneration: generation,
    previousGeneration:
        currentGeneration != null && generation != currentGeneration,
  );

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}
