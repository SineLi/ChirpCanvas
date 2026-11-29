import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'bird_catalog.dart';
import 'demo_data.dart';

const _pointTarget = 16.0;
const _plotHeight = 124.0;

class DetectionDistribution extends StatelessWidget {
  const DetectionDistribution({
    super.key,
    required this.todayEntries,
    required this.now,
    required this.selectedHour,
    required this.onHourSelected,
  });

  final List<Detection> todayEntries;
  final DateTime now;
  final int? selectedHour;
  final ValueChanged<int> onHourSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card.filled(
      color: colors.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('今日识别分布', style: theme.textTheme.titleLarge),
                ),
                Text(
                  '现在 ${formatTime(now)}',
                  style: theme.textTheme.labelMedium,
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) => _DayPlot(
                entries: todayEntries,
                now: now,
                width: constraints.maxWidth,
                selectedHour: selectedHour,
                onHourSelected: onHourSelected,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DayPlot extends StatelessWidget {
  const _DayPlot({
    required this.entries,
    required this.now,
    required this.width,
    required this.selectedHour,
    required this.onHourSelected,
  });

  final List<Detection> entries;
  final DateTime now;
  final double width;
  final int? selectedHour;
  final ValueChanged<int> onHourSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final byBird = <Bird, List<Detection>>{};
    for (final entry in entries) {
      byBird.putIfAbsent(entry.bird, () => []).add(entry);
    }
    final scaler = MediaQuery.textScalerOf(context);
    final inset = math.min(_pointTarget / 2, width / 2);
    // Positions share one local-clock scale, including the hour bands and elapsed fill.
    double hourPosition(double hour) => inset + hour * (width - 2 * inset) / 24;
    double timePosition(DateTime time) =>
        hourPosition(time.hour + (time.minute * 60 + time.second) / 3600);
    final nowX = timePosition(now);
    const hours = [0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24];
    final labelStep = width >= scaler.scale(600) ? 2 : 4;
    final tickWidth = math.min(width / (24 ~/ labelStep + 1), scaler.scale(44));

    return Column(
      children: [
        SizedBox(
          width: width,
          height: _plotHeight,
          child: Stack(
            children: [
              Positioned(
                top: 0,
                bottom: 0,
                left: inset,
                width: nowX - inset,
                child: ColoredBox(
                  color: colors.primary.withValues(alpha: 0.10),
                ),
              ),
              Positioned.fill(
                left: inset,
                right: inset,
                child: Row(
                  children: [
                    for (var hour = 0; hour < 24; hour += hourBandSize)
                      Expanded(
                        child: _HourBand(
                          hour: hour,
                          selected: selectedHour == hour,
                          onSelected: onHourSelected,
                        ),
                      ),
                  ],
                ),
              ),
              // Grid lines sit above the hour bands without intercepting taps.
              Positioned.fill(
                child: IgnorePointer(
                  child: Stack(
                    children: [
                      for (final hour in hours)
                        Positioned(
                          top: 0,
                          bottom: 0,
                          left: hourPosition(hour.toDouble()),
                          child: VerticalDivider(
                            width: 1,
                            color: colors.outlineVariant,
                          ),
                        ),
                      Positioned(
                        top: 0,
                        bottom: 0,
                        left: nowX,
                        child: VerticalDivider(width: 1, color: colors.primary),
                      ),
                    ],
                  ),
                ),
              ),
              if (byBird.isEmpty)
                const IgnorePointer(child: Center(child: Text('今日暂无识别记录')))
              else
                Column(
                  children: [
                    for (final bird in Bird.values)
                      if (byBird[bird] case final detections?)
                        _SpeciesTrack(
                          entries: detections,
                          height: _plotHeight / byBird.length,
                          position: timePosition,
                          onHourSelected: onHourSelected,
                        ),
                  ],
                ),
            ],
          ),
        ),
        SizedBox(
          width: width,
          height: scaler.scale(18) + 5,
          child: Stack(
            children: [
              for (final hour in hours)
                if (hour % labelStep == 0)
                  Positioned(
                    top: 5,
                    left: (hourPosition(hour.toDouble()) - tickWidth / 2).clamp(
                      0.0,
                      width - tickWidth,
                    ),
                    width: tickWidth,
                    child: Text(
                      formatHour(hour),
                      textAlign: switch (hour) {
                        0 => TextAlign.start,
                        24 => TextAlign.end,
                        _ => TextAlign.center,
                      },
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HourBand extends StatelessWidget {
  const _HourBand({
    required this.hour,
    required this.selected,
    required this.onSelected,
  });

  final int hour;
  final bool selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.tertiary;
    void select() => onSelected(hour);

    return Semantics(
      button: true,
      selected: selected,
      label: '${formatHourRange(hour)} 识别记录',
      onTap: select,
      child: Material(
        color: selected ? color.withValues(alpha: 0.32) : Colors.transparent,
        child: InkWell(
          onTap: select,
          excludeFromSemantics: true,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _SpeciesTrack extends StatelessWidget {
  const _SpeciesTrack({
    required this.entries,
    required this.height,
    required this.position,
    required this.onHourSelected,
  });

  final List<Detection> entries;
  final double height;
  final double Function(DateTime) position;
  final ValueChanged<int> onHourSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ordered = entries.toList()..sort((a, b) => a.time.compareTo(b.time));
    final lastXByLane = <double>[];
    final points = <({Detection entry, double x, int lane})>[];
    for (final entry in ordered) {
      final x = position(entry.time);
      var lane = lastXByLane.indexWhere((lastX) => x - lastX >= _pointTarget);
      // Offset overlapping points within the species row, preserving their times.
      if (lane == -1) {
        lane = lastXByLane.length;
        lastXByLane.add(x);
      } else {
        lastXByLane[lane] = x;
      }
      points.add((entry: entry, x: x, lane: lane));
    }
    final gaps = lastXByLane.length - 1;
    // Tight clusters fit their track without stretching the day plot.
    final laneSpacing = gaps > 0
        ? math.min(
            _pointTarget,
            math.max(0.0, height - _pointTarget - 2) / gaps,
          )
        : 0.0;
    final pointHeight = _pointTarget + gaps * laneSpacing;

    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              child: Divider(height: 1, color: colors.outlineVariant),
            ),
          ),
          for (final point in points)
            Positioned(
              key: ValueKey(point.entry),
              left: point.x - _pointTarget / 2,
              top: (height - pointHeight) / 2 + point.lane * laneSpacing,
              child: _DetectionPoint(
                entry: point.entry,
                onPressed: () =>
                    onHourSelected(hourBandStart(point.entry.time.hour)),
              ),
            ),
        ],
      ),
    );
  }
}

class _DetectionPoint extends StatefulWidget {
  const _DetectionPoint({required this.entry, required this.onPressed});

  final Detection entry;
  final VoidCallback onPressed;

  @override
  State<_DetectionPoint> createState() => _DetectionPointState();
}

class _DetectionPointState extends State<_DetectionPoint> {
  final _tooltip = GlobalKey<TooltipState>();

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final label =
        '${entry.bird.label} · ${formatDate(entry.time)} ${formatTime(entry.time)}';
    return Semantics(
      label: label,
      container: true,
      child: Tooltip(
        key: _tooltip,
        message: label,
        triggerMode: TooltipTriggerMode.manual,
        excludeFromSemantics: true,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () {
            widget.onPressed();
            _tooltip.currentState?.ensureTooltipVisible();
          },
          child: SizedBox.square(
            dimension: _pointTarget,
            child: Icon(
              Icons.circle,
              size: 9,
              color: entry.bird.markerColorFor(Theme.of(context).brightness),
            ),
          ),
        ),
      ),
    );
  }
}
