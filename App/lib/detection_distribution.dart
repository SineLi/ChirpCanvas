import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'bird_catalog.dart';
import 'demo_data.dart';
import 'detection.dart';

const _pointRadius = 3.5;
const _pointOpacity = 0.52;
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
    final species = todayEntries.map((event) => event.bird).toSet().toList()
      ..sort((a, b) => a.deploymentIndex.compareTo(b.deploymentIndex));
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
                if (species.isNotEmpty)
                  IconButton(
                    tooltip: '鸟种颜色图例',
                    onPressed: () => _showLegend(context, species),
                    icon: const Icon(Icons.palette_outlined, size: 20),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) => _DayPlot(
                entries: todayEntries,
                species: species,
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
    required this.species,
    required this.now,
    required this.width,
    required this.selectedHour,
    required this.onHourSelected,
  });

  final List<Detection> entries;
  final List<BirdSpecies> species;
  final DateTime now;
  final double width;
  final int? selectedHour;
  final ValueChanged<int> onHourSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final inset = math.min(_pointRadius, width / 2);
    // Positions share one local-clock scale, including the hour bands and elapsed fill.
    double hourPosition(double hour) => inset + hour * (width - 2 * inset) / 24;
    final nowX = hourPosition(_chartHour(now));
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
              if (entries.isEmpty)
                const IgnorePointer(child: Center(child: Text('今日暂无识别记录')))
              else
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _ScatterPainter(
                        entries: entries,
                        species: species,
                        brightness: theme.brightness,
                        inset: inset,
                      ),
                    ),
                  ),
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

double _chartHour(DateTime time) =>
    time.hour + (time.minute * 60 + time.second) / 3600;

Color _pointColor(BirdSpecies bird, Brightness brightness) =>
    bird.markerColorFor(brightness).withValues(alpha: _pointOpacity);

class _ScatterPainter extends CustomPainter {
  const _ScatterPainter({
    required this.entries,
    required this.species,
    required this.brightness,
    required this.inset,
  });

  final List<Detection> entries;
  final List<BirdSpecies> species;
  final Brightness brightness;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) {
    final availableHeight = size.height - 2 * _pointRadius;
    // Keep the plotting height fixed. Crowded species share lanes, where
    // the translucent marks still accumulate for repeated observations.
    final laneCount = math.min(
      species.length,
      math.max(1, (availableHeight / 6).floor()),
    );
    final lanes = {
      for (final (index, bird) in species.indexed)
        bird: (
          y:
              _pointRadius +
              (index % laneCount + 0.5) * availableHeight / laneCount,
          color: _pointColor(bird, brightness),
        ),
    };
    final paint = Paint();
    for (final entry in entries) {
      final lane = lanes[entry.bird]!;
      final x = inset + _chartHour(entry.time) * (size.width - 2 * inset) / 24;
      canvas.drawCircle(
        Offset(x, lane.y),
        _pointRadius,
        paint..color = lane.color,
      );
    }
  }

  @override
  bool shouldRepaint(_ScatterPainter old) =>
      entries != old.entries ||
      brightness != old.brightness ||
      inset != old.inset;
}

void _showLegend(BuildContext context, List<BirdSpecies> species) {
  showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) {
      final theme = Theme.of(context);
      return SafeArea(
        top: false,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: species.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return ListTile(
                title: Text('鸟种颜色图例', style: theme.textTheme.titleMedium),
              );
            }
            final bird = species[index - 1];
            return ListTile(
              dense: true,
              leading: Icon(
                Icons.circle,
                color: _pointColor(bird, theme.brightness),
              ),
              title: Text(bird.label),
            );
          },
        ),
      );
    },
  );
}
