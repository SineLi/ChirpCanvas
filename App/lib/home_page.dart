import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'bird_catalog.dart';
import 'frame_controller.dart';
import 'frame_dates.dart';
import 'detection.dart';
import 'detection_distribution.dart';
import 'detection_list.dart';
import 'ui.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.frame,
    required this.openHistory,
    required this.openSettings,
    this.toolbarAction,
  });

  final FrameController frame;
  final VoidCallback openHistory;
  final VoidCallback openSettings;
  final Widget? toolbarAction;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  DateTime _now = DateTime.now();
  int? _selectedHour;
  late Timer _clock;

  @override
  void initState() {
    super.initState();
    _scheduleClockTick();
  }

  void _scheduleClockTick() {
    const minute = Duration.millisecondsPerMinute;
    final elapsed = DateTime.now().millisecondsSinceEpoch % minute;
    _clock = Timer(Duration(milliseconds: minute - elapsed), () {
      final now = DateTime.now();
      setState(() {
        if (!DateUtils.isSameDay(_now, now)) _selectedHour = null;
        _now = now;
      });
      _scheduleClockTick();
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
    final today = frame.log.forDay(_now);
    final selectedHour = _selectedHour;
    final visible = selectedHour == null
        ? today
        : today
              .where(
                (entry) =>
                    entry.timeValid &&
                    hourBandStart(entry.time.hour) == selectedHour,
              )
              .toList();
    final newBirds = {
      for (final first in frame.log.firstBySpecies.values)
        if (DateUtils.isSameDay(first.time, _now)) first.bird,
    };
    final newEntries = <BirdSpecies, Detection>{};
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
                        frame.syncLabel(_now),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: statusStyle,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [?widget.toolbarAction],
          ),
          SliverToBoxAdapter(
            child: PageContent(
              bottom: 0,
              children: [
                DetectionDistribution(
                  todayEntries: today
                      .where((entry) => entry.timeValid)
                      .toList(),
                  now: _now,
                  selectedHour: selectedHour,
                  onHourSelected: _selectHour,
                ),
                if (connection == FrameConnection.unpaired ||
                    connection == FrameConnection.pairingError) ...[
                  const SizedBox(height: 10),
                  Card.outlined(
                    child: ListTile(
                      title: Text(
                        connection == FrameConnection.unpaired
                            ? '配对相框后可同步识别记录'
                            : '配对信息失效，请重新配对',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: widget.openSettings,
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          selectedHour == null
                              ? '今日识别记录'
                              : '${formatHourRange(selectedHour)} 识别记录',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      if (frame.isConnected &&
                          MediaQuery.sizeOf(context).width >= 800)
                        TextButton(
                          onPressed: frame.isSyncing ? null : frame.syncHistory,
                          child: const Text('同步记录'),
                        ),
                      TextButton(
                        onPressed: widget.openHistory,
                        child: const Text('查看历史'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (visible.isEmpty)
            SliverToBoxAdapter(
              child: PageContent(
                top: 0,
                bottom: 0,
                children: [
                  Card.outlined(
                    child: ListTile(
                      leading: const Icon(Icons.history),
                      title: Text(
                        selectedHour == null ? '今天暂无同步记录' : '这个时段暂无识别记录',
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            PageSliver(
              sliver: DetectionList(
                entries: visible,
                log: frame.log,
                newEventSequences: newEntries.values
                    .map((entry) => entry.eventSeq)
                    .toSet(),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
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
