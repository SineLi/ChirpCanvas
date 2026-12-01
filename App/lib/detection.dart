import 'package:flutter/material.dart';

import 'bird_catalog.dart';

/// 展示事件，逐窗来源的序号标识第一个命中窗和鸟种。
class Detection {
  const Detection({
    required this.eventSeq,
    required this.bird,
    required this.time,
    this.endedAt,
    this.hitCount,
    this.timeValid = true,
    this.logGeneration,
    this.previousGeneration = false,
  });

  final int eventSeq;
  final BirdSpecies bird;
  final DateTime time;
  final DateTime? endedAt;
  final int? hitCount;
  final bool timeValid;
  final BigInt? logGeneration;
  final bool previousGeneration;

  @override
  bool operator ==(Object other) =>
      other is Detection &&
      eventSeq == other.eventSeq &&
      bird == other.bird &&
      time == other.time &&
      endedAt == other.endedAt &&
      hitCount == other.hitCount &&
      timeValid == other.timeValid &&
      logGeneration == other.logGeneration &&
      previousGeneration == other.previousGeneration;

  @override
  int get hashCode => Object.hash(
    eventSeq,
    bird,
    time,
    endedAt,
    hitCount,
    timeValid,
    logGeneration,
    previousGeneration,
  );
}

/// Immutable query results indexed once per sync. The UI reads just the
/// selected days or species from the current snapshot.
class DetectionLog {
  DetectionLog(Iterable<Detection> events) {
    final ordered = events.toList()
      ..sort((a, b) {
        if (a.timeValid != b.timeValid) return a.timeValid ? -1 : 1;
        if (!a.timeValid && a.previousGeneration != b.previousGeneration) {
          return a.previousGeneration ? 1 : -1;
        }
        final byTime = a.timeValid ? b.time.compareTo(a.time) : 0;
        return byTime != 0 ? byTime : b.eventSeq.compareTo(a.eventSeq);
      });
    final byDay = <DateTime, List<Detection>>{};
    final bySpecies = <BirdSpecies, List<Detection>>{};
    for (final event in ordered) {
      if (event.timeValid) {
        byDay.putIfAbsent(DateUtils.dateOnly(event.time), () => []).add(event);
      }
      bySpecies.putIfAbsent(event.bird, () => []).add(event);
    }
    days = Map.unmodifiable(
      byDay.map(
        (day, events) => MapEntry(day, List<Detection>.unmodifiable(events)),
      ),
    );
    _bySpecies = Map.unmodifiable(
      bySpecies.map(
        (bird, events) => MapEntry(bird, List<Detection>.unmodifiable(events)),
      ),
    );
    firstBySpecies = Map.unmodifiable(
      bySpecies.map(
        (bird, events) => MapEntry(
          bird,
          events.lastWhere(
            (event) => event.timeValid,
            orElse: () => events.last,
          ),
        ),
      ),
    );
    unconfirmed = List.unmodifiable(ordered.where((event) => !event.timeValid));
  }

  static final empty = DetectionLog(const []);

  late final Map<DateTime, List<Detection>> days;
  late final Map<BirdSpecies, Detection> firstBySpecies;
  late final List<Detection> unconfirmed;
  late final Map<BirdSpecies, List<Detection>> _bySpecies;

  List<Detection> forDay(DateTime time) =>
      days[DateUtils.dateOnly(time)] ?? const [];

  List<Detection> forSpecies(BirdSpecies bird) => _bySpecies[bird] ?? const [];
}
