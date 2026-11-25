import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'bird_catalog.dart';
import 'demo_data.dart';
import 'detection_distribution.dart';
import 'detection_list.dart';
import 'ui.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.frame,
    required this.openHistory,
    required this.openSettings,
    required this.demoMenu,
  });

  final DemoFrame frame;
  final VoidCallback openHistory;
  final VoidCallback openSettings;
  final Widget demoMenu;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  DateTime _now = DateTime.now();
  int? _selectedHour;
  late final Timer _clock;

  @override
  void initState() {
    super.initState();
    // Refresh the time marker even while the simulated frame is idle.
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      final now = DateTime.now();
      setState(() {
        if (!DateUtils.isSameDay(_now, now)) _selectedHour = null;
        _now = now;
      });
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  void _selectHour(int hour) {
    setState(() => _selectedHour = _selectedHour == hour ? null : hour);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final frame = widget.frame;
    final today = frame.history
        .where((entry) => DateUtils.isSameDay(entry.time, _now))
        .toList();
    final selectedHour = _selectedHour;
    final visible = selectedHour == null
        ? today
        : today
              .where((entry) => hourBandStart(entry.time.hour) == selectedHour)
              .toList();
    final newBirds = {
      for (final first in firstDetectionsByBird(frame.history).values)
        if (DateUtils.isSameDay(first.time, _now)) first.bird,
    };
    final newEntries = <Bird, Detection>{};
    for (final entry in visible) {
      if (!newBirds.contains(entry.bird)) continue;
      final latest = newEntries[entry.bird];
      if (latest == null || entry.time.isAfter(latest.time)) {
        newEntries[entry.bird] = entry;
      }
    }
    final connection = frame.connection;
    final statusColor = theme.colorScheme.onSurfaceVariant;
    final statusStyle = theme.textTheme.labelMedium?.copyWith(
      color: statusColor,
    );
    final statusIconColor = statusColor.withValues(alpha: 0.64);

    return RefreshIndicator(
      onRefresh: frame.syncHistory,
      notificationPredicate: (notification) =>
          notification.depth == 0 && frame.isConnected,
      child: CustomScrollView(
        scrollBehavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: {
            ...ScrollConfiguration.of(context).dragDevices,
            PointerDeviceKind.mouse,
          },
        ),
        physics: const AlwaysScrollableScrollPhysics(),
        key: const PageStorageKey('home'),
        slivers: [
          SliverAppBar.large(
            expandedHeight: pageAppBarExpandedHeight,
            title: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ChirpCanvas',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(connection.icon, size: 12, color: statusIconColor),
                    const SizedBox(width: 4),
                    Text(connection.label, style: statusStyle),
                    const SizedBox(width: 10),
                    if (frame.isSyncing &&
                        !MediaQuery.disableAnimationsOf(context))
                      _SpinningSyncIcon(color: statusIconColor)
                    else
                      Icon(
                        Icons.sync_rounded,
                        size: 12,
                        color: statusIconColor,
                      ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        frame.syncLabel(DateTime.now()),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: statusStyle,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              if (!frame.isConnected)
                IconButton(
                  icon: Icon(connection.icon),
                  tooltip: '打开相框设置',
                  onPressed: widget.openSettings,
                ),
              widget.demoMenu,
            ],
          ),
          SliverToBoxAdapter(
            child: PageContent(
              children: [
                DetectionDistribution(
                  todayEntries: today,
                  now: _now,
                  selectedHour: selectedHour,
                  onHourSelected: _selectHour,
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        selectedHour == null
                            ? '今日识别记录'
                            : '${formatHourRange(selectedHour)} 识别记录',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    TextButton(
                      onPressed: widget.openHistory,
                      child: const Text('查看历史'),
                    ),
                  ],
                ),
                if (visible.isEmpty)
                  Card.outlined(
                    child: ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(
                        selectedHour == null ? '今天暂无同步记录' : '这个时段暂无识别记录',
                      ),
                    ),
                  )
                else
                  DetectionList(
                    entries: visible,
                    history: frame.history,
                    newEntries: newEntries.values.toSet(),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SpinningSyncIcon extends StatefulWidget {
  const _SpinningSyncIcon({required this.color});

  final Color color;

  @override
  State<_SpinningSyncIcon> createState() => _SpinningSyncIconState();
}

class _SpinningSyncIconState extends State<_SpinningSyncIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  )..repeat();

  @override
  void dispose() {
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _rotation,
    child: Icon(Icons.sync_rounded, size: 12, color: widget.color),
  );
}
