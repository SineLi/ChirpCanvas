import 'package:flutter/material.dart';

import 'bird_catalog.dart';

/// A frame log event. The frame's sequence number is stable across syncs.
class Detection {
  const Detection({
    required this.eventSeq,
    required this.bird,
    required this.time,
    this.endedAt,
    this.hitCount,
    this.timeValid = true,
  });

  final int eventSeq;
  final BirdSpecies bird;
  final DateTime time;
  final DateTime? endedAt;
  final int? hitCount;
  final bool timeValid;

  @override
  bool operator ==(Object other) =>
      other is Detection &&
      eventSeq == other.eventSeq &&
      bird == other.bird &&
      time == other.time &&
      endedAt == other.endedAt &&
      hitCount == other.hitCount &&
      timeValid == other.timeValid;

  @override
  int get hashCode =>
      Object.hash(eventSeq, bird, time, endedAt, hitCount, timeValid);
}

/// Immutable query results indexed once per sync. The UI reads just the
/// selected days or species from the current snapshot.
class DetectionLog {
  DetectionLog(Iterable<Detection> events) {
    final ordered = events.toList()
      ..sort((a, b) {
        final byTime = b.time.compareTo(a.time);
        return byTime != 0 ? byTime : b.eventSeq.compareTo(a.eventSeq);
      });
    final byDay = <DateTime, List<Detection>>{};
    final bySpecies = <BirdSpecies, List<Detection>>{};
    for (final event in ordered) {
      byDay.putIfAbsent(DateUtils.dateOnly(event.time), () => []).add(event);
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
      bySpecies.map((bird, events) => MapEntry(bird, events.last)),
    );
  }

  static final empty = DetectionLog(const []);

  late final Map<DateTime, List<Detection>> days;
  late final Map<BirdSpecies, Detection> firstBySpecies;
  late final Map<BirdSpecies, List<Detection>> _bySpecies;

  List<Detection> forDay(DateTime time) =>
      days[DateUtils.dateOnly(time)] ?? const [];

  List<Detection> forSpecies(BirdSpecies bird) => _bySpecies[bird] ?? const [];
}
