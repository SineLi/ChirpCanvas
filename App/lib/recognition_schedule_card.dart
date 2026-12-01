import 'package:flutter/material.dart';

import 'frame_controller.dart';
import 'frame_dates.dart';
import 'ui.dart';

class RecognitionScheduleCard extends StatelessWidget {
  const RecognitionScheduleCard({super.key, required this.frame});

  final FrameController frame;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 16, 10),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前状态',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      frame.recognitionLabel,
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                ),
                MergeSemantics(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          '按计划识别',
                          style: theme.textTheme.labelMedium,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Switch(
                        value: !frame.recognitionStopped,
                        onChanged: frame.isConnected
                            ? (enabled) => saveFrameChange(
                                context,
                                () => frame.setRecognitionStopped(!enabled),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, indent: 20, endIndent: 20),
          InkWell(
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => _RecognitionScheduleDetails(frame: frame),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('每日安排', style: theme.textTheme.titleSmall),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _RecognitionCoverage(frame: frame),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RecognitionCoverage extends StatelessWidget {
  const _RecognitionCoverage({required this.frame});

  static const _ticks = [0, 6, 12, 18, 24];
  final FrameController frame;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeColor = frame.recognitionStopped
        ? colors.onSurface.withValues(alpha: 0.38)
        : colors.primary;
    final intervals = frame.recognitionCoverage.toList();
    const day = Duration.minutesPerDay;
    final coverageLabel = switch (intervals) {
      [] => '全天暂停',
      [(start: 0, end: day)] => '全天识别',
      _ =>
        intervals
            .map(
              (interval) =>
                  '${_minuteLabel(interval.start)}至${_minuteLabel(interval.end)}',
            )
            .join('、'),
    };
    return Semantics(
      excludeSemantics: true,
      label: '每日识别计划：$coverageLabel',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 16,
              child: LayoutBuilder(
                builder: (context, constraints) => Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: colors.surfaceContainerHighest),
                    for (final interval in intervals)
                      Positioned(
                        left: constraints.maxWidth * interval.start / day,
                        width:
                            constraints.maxWidth *
                            (interval.end - interval.start) /
                            day,
                        top: 0,
                        bottom: 0,
                        child: ColoredBox(color: activeColor),
                      ),
                    for (final hour in _ticks.skip(1).take(3))
                      Positioned(
                        left: constraints.maxWidth * hour / 24 - 0.5,
                        width: 1,
                        top: 0,
                        bottom: 0,
                        child: ColoredBox(
                          color: colors.surface.withValues(alpha: 0.7),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (context, constraints) {
              final style = theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              );
              final sample = TextPainter(
                text: TextSpan(text: '24:00', style: style),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout();
              final labelSize = sample.size;
              sample.dispose();
              final width = constraints.maxWidth;
              final hours = switch (width / (labelSize.width + 8)) {
                >= 5 => _ticks,
                >= 3 => const [0, 12, 24],
                _ => const [0, 24],
              };
              final labelWidth = (labelSize.width + 2).clamp(
                0.0,
                width / hours.length,
              );
              return SizedBox(
                height: labelSize.height,
                child: Stack(
                  children: [
                    for (final hour in hours)
                      Positioned(
                        left: (width * hour / 24 - labelWidth / 2).clamp(
                          0.0,
                          width - labelWidth,
                        ),
                        width: labelWidth,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(formatHour(hour), style: style),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _RecognitionScheduleDetails extends StatelessWidget {
  const _RecognitionScheduleDetails({required this.frame});

  final FrameController frame;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: CustomScrollView(
      slivers: [
        const SliverAppBar.large(
          title: Text('识别时间'),
          expandedHeight: pageAppBarExpandedHeight,
        ),
        SliverSafeArea(
          top: false,
          sliver: SliverToBoxAdapter(
            child: PageContent(
              children: [
                ListenableBuilder(
                  listenable: frame,
                  builder: (context, _) =>
                      _RecognitionScheduleEditor(frame: frame),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _RecognitionScheduleEditor extends StatelessWidget {
  const _RecognitionScheduleEditor({required this.frame});

  final FrameController frame;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final windows = frame.recognitionWindows;
    final canEdit = frame.isConnected;
    final mode = frame.recognitionScheduleMode;
    final limit = frame.recognitionWindowLimit;
    final canAdd = canEdit && (limit == null || windows.length < limit);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('每日安排', style: theme.textTheme.titleLarge),
            if (!canEdit)
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.info_outline_rounded),
                title: Text('相框未连接，重新连接后可编辑安排。'),
              ),
            const SizedBox(height: 12),
            _RecognitionCoverage(frame: frame),
            const SizedBox(height: 12),
            SegmentedButton<RecognitionScheduleMode>(
              expandedInsets: EdgeInsets.zero,
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                visualDensity: VisualDensity.compact,
              ),
              segments: [
                for (final option in RecognitionScheduleMode.values)
                  ButtonSegment(
                    value: option,
                    label: Text(option.label, textAlign: TextAlign.center),
                  ),
              ],
              selected: {mode},
              onSelectionChanged: canEdit
                  ? (selection) => saveFrameChange(
                      context,
                      () => frame.setRecognitionScheduleMode(selection.single),
                    )
                  : null,
            ),
            const SizedBox(height: 8),
            if (windows.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  mode == RecognitionScheduleMode.recognizeWithin
                      ? '未添加识别时段，计划全天暂停。'
                      : '未添加暂停时段，计划全天识别。',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            for (final (index, window) in windows.indexed)
              ListTile(
                dense: true,
                minTileHeight: 44,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule_rounded, size: 18),
                title: Text(_windowLabel(context, window)),
                onTap: canEdit ? () => _editWindow(context, index) : null,
                trailing: IconButton(
                  tooltip: '删除时段 ${_windowLabel(context, window)}',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: canEdit
                      ? () => saveFrameChange(
                          context,
                          () => frame.setRecognitionSchedule(
                            [...windows]..removeAt(index),
                          ),
                        )
                      : null,
                ),
              ),
            const Divider(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: canAdd ? () => _editWindow(context) : null,
                icon: const Icon(Icons.add, size: 18),
                label: Text(canEdit && !canAdd ? '已达相框时段上限' : '添加时段'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editWindow(BuildContext context, [int? index]) async {
    final mode = frame.recognitionScheduleMode;
    final initial = index != null
        ? frame.recognitionWindows[index]
        : switch (mode) {
            RecognitionScheduleMode.pauseWithin => const RecognitionWindow(
              TimeOfDay(hour: 22, minute: 0),
              TimeOfDay(hour: 7, minute: 0),
            ),
            RecognitionScheduleMode.recognizeWithin => const RecognitionWindow(
              TimeOfDay(hour: 8, minute: 0),
              TimeOfDay(hour: 18, minute: 0),
            ),
          };
    var start = initial.start;
    var end = initial.end;
    final window = await showDialog<RecognitionWindow>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          Future<void> pickTime({required bool isStart}) async {
            final time = await showTimePicker(
              context: context,
              initialTime: isStart ? start : end,
              helpText: isStart ? '开始时间' : '结束时间',
              builder: (context, child) => Localizations.override(
                context: context,
                locale: const Locale('zh', 'CN'),
                child: MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(alwaysUse24HourFormat: true),
                  child: child!,
                ),
              ),
            );
            if (time == null || !context.mounted) return;
            setState(() {
              if (isStart) {
                start = time;
              } else {
                end = time;
              }
            });
          }

          final selection = RecognitionWindow(start, end);
          return AlertDialog(
            title: Text(index == null ? '添加时段' : '编辑时段'),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('开始时间'),
                  trailing: Text(_timeLabel(context, start)),
                  onTap: () => pickTime(isStart: true),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('结束时间'),
                  trailing: Text(_timeLabel(context, end)),
                  onTap: () => pickTime(isStart: false),
                ),
                if (start == end)
                  Text(
                    '开始和结束时间需不同',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  )
                else if (selection.crossesMidnight)
                  const Text('结束时间为次日'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: start == end
                    ? null
                    : () => Navigator.pop(context, selection),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (window == null || !context.mounted) return;
    if (!frame.isConnected) {
      showFeedback(context, '相框已断开，时段未保存。');
      return;
    }
    final windows = [...frame.recognitionWindows];
    final target = index == null ? null : windows.indexOf(initial);
    if (frame.recognitionScheduleMode != mode || target == -1) {
      showFeedback(context, '识别安排已变更，请重新编辑。');
      return;
    }
    if (windows.indexed.any(
      (item) =>
          item.$1 != target &&
          item.$2.start == window.start &&
          item.$2.end == window.end,
    )) {
      showFeedback(context, '已存在相同的时段。');
      return;
    }
    if (target == null) {
      windows.add(window);
    } else {
      windows[target] = window;
    }
    await saveFrameChange(context, () => frame.setRecognitionSchedule(windows));
  }
}

String _timeLabel(BuildContext context, TimeOfDay time) =>
    MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(time, alwaysUse24HourFormat: true);

String _minuteLabel(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

String _windowLabel(BuildContext context, RecognitionWindow window) =>
    '${_timeLabel(context, window.start)}–${_timeLabel(context, window.end)}'
    '${window.crossesMidnight ? '（次日）' : ''}';
