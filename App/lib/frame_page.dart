import 'dart:async';

import 'package:flutter/material.dart';

import 'demo_data.dart';
import 'onboarding_page.dart';
import 'network_access.dart';
import 'recognition_schedule_card.dart';
import 'ui.dart';

class FramePage extends StatelessWidget {
  const FramePage({
    super.key,
    required this.frame,
    required this.demoMenu,
    required this.onDarkModeChanged,
    required this.onPaired,
  });

  final DemoFrame frame;
  final Widget demoMenu;
  final ValueChanged<bool> onDarkModeChanged;
  final VoidCallback onPaired;

  @override
  Widget build(BuildContext context) {
    const toolbarHeight = 64.0;
    final topPadding = MediaQuery.paddingOf(context).top;
    final network = AppNetworkAccess.of(context);
    final paired = frame.connection != DemoConnection.unpaired;
    final content = PageContent(
      children: [
        if (paired)
          _PairedFrameContent(frame: frame, onConnect: () => _connect(context))
        else
          _FrameOverviewCard(
            frame: frame,
            now: DateTime.now(),
            onConnect: () => _pair(context),
          ),
        const _SettingsSectionHeader(title: '位置与隐私'),
        if (paired) ...[_LocationCard(frame: frame), const SizedBox(height: 8)],
        Card.outlined(
          child: SwitchListTile(
            secondary: const Icon(Icons.public_outlined),
            title: const Text('允许App访问网络'),
            subtitle: network.saveFailed
                ? const Text('设置未能保存，本次运行仍然生效。')
                : null,
            value: network.allowed,
            onChanged: network.onChanged,
          ),
        ),
        const _SettingsSectionHeader(title: '外观'),
        Card.outlined(
          child: SwitchListTile(
            secondary: const Icon(Icons.dark_mode_outlined),
            title: const Text('暗色模式'),
            value: Theme.of(context).brightness == Brightness.dark,
            onChanged: onDarkModeChanged,
          ),
        ),
        const _SettingsSectionHeader(title: '关于'),
        Card.outlined(
          child: ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: const Text('关于 ChirpCanvas'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(
              context,
            ).push<void>(MaterialPageRoute(builder: (_) => const _AboutPage())),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, viewport) => CustomScrollView(
        key: const PageStorageKey('frame'),
        slivers: [
          SliverAppBar.large(
            expandedHeight: pageAppBarExpandedHeight,
            toolbarHeight: toolbarHeight,
            title: const Text('相框设置'),
            actions: [demoMenu],
          ),
          SliverToBoxAdapter(
            child: ConstrainedBox(
              // Leave room for the toolbar to collapse even on a short page.
              constraints: BoxConstraints(
                minHeight: (viewport.maxHeight - toolbarHeight - topPadding)
                    .clamp(0.0, viewport.maxHeight),
              ),
              child: Align(alignment: Alignment.topCenter, child: content),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pair(BuildContext context) async {
    final paired = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (routeContext) => DevicePairingPage(
          showBack: true,
          onPaired: () => Navigator.of(routeContext).pop(true),
        ),
      ),
    );
    if (paired == true && context.mounted) _connect(context);
  }

  void _connect(BuildContext context) {
    final wasUnpaired = frame.connection == DemoConnection.unpaired;
    frame.connect();
    if (wasUnpaired) onPaired();
    showFeedback(context, '演示相框已连接');
  }
}

class _PairedFrameContent extends StatefulWidget {
  const _PairedFrameContent({required this.frame, required this.onConnect});

  final DemoFrame frame;
  final VoidCallback onConnect;

  @override
  State<_PairedFrameContent> createState() => _PairedFrameContentState();
}

class _PairedFrameContentState extends State<_PairedFrameContent> {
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
      setState(() {});
      _scheduleClockTick();
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FrameOverviewCard(
          frame: widget.frame,
          now: now,
          onConnect: widget.onConnect,
        ),
        const _SettingsSectionHeader(title: '识别设置'),
        RecognitionScheduleCard(frame: widget.frame, now: now),
      ],
    );
  }
}

class _AboutPage extends StatelessWidget {
  const _AboutPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: CustomScrollView(
      slivers: [
        const SliverAppBar.large(
          title: Text('关于'),
          expandedHeight: pageAppBarExpandedHeight,
        ),
        SliverToBoxAdapter(
          child: PageContent(
            children: [
              Card.outlined(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ChirpCanvas',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      const Text('离线鸟鸣识别相框的配套应用，可用于查看识别记录和管理相框。'),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _SettingsSectionHeader extends StatelessWidget {
  const _SettingsSectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}

class _FrameOverviewCard extends StatelessWidget {
  const _FrameOverviewCard({
    required this.frame,
    required this.now,
    required this.onConnect,
  });

  final DemoFrame frame;
  final DateTime now;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final paired = frame.connection != DemoConnection.unpaired;
    return Card.filled(
      color: colors.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              paired ? frame.name : '连接相框',
                              style: theme.textTheme.titleLarge?.copyWith(
                                color: colors.onSecondaryContainer,
                              ),
                            ),
                          ),
                          if (paired) ...[
                            const SizedBox(width: 4),
                            const IconButton(
                              tooltip: '设备改名（预留）',
                              visualDensity: VisualDensity.compact,
                              onPressed: null,
                              icon: Icon(Icons.edit_outlined, size: 16),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Text(
                      paired
                          ? '固件版本 ${frame.firmwareVersion}'
                          : '搜索附近设备或扫描相框二维码',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        frame.connection.icon,
                        size: 16,
                        color: colors.onSecondaryContainer,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          frame.connection.label,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colors.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Divider(
              height: 24,
              color: colors.onSecondaryContainer.withValues(alpha: 0.18),
            ),
            if (paired)
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '记录同步',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        frame.syncLabel(now),
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: colors.onSecondaryContainer,
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton.icon(
                        onPressed: frame.isConnected && !frame.isSyncing
                            ? frame.syncHistory
                            : null,
                        icon: const Icon(Icons.sync_rounded, size: 18),
                        label: const Text('手动同步'),
                      ),
                      if (!frame.isConnected)
                        OutlinedButton.icon(
                          onPressed: onConnect,
                          icon: const Icon(Icons.bluetooth_rounded),
                          label: const Text('重新连接'),
                        ),
                    ],
                  ),
                ],
              )
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.tonalIcon(
                  onPressed: onConnect,
                  icon: const Icon(Icons.bluetooth_searching_rounded, size: 18),
                  label: const Text('配对相框'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LocationCard extends StatelessWidget {
  const _LocationCard({required this.frame});

  final DemoFrame frame;

  void _apply(BuildContext context, String? city) {
    if (!frame.isConnected) return;
    frame.setCity(city);
    showFeedback(context, city == null ? '已清除位置' : '演示位置已同步');
  }

  Future<void> _chooseCity(BuildContext context) async {
    final city = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('选择城市'),
        children: [
          for (final city in DemoFrame.cities)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, city),
              child: Text(city),
            ),
        ],
      ),
    );
    if (city != null && context.mounted) _apply(context, city);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final city = frame.city;
    return Card.outlined(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前城市',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        city ?? '尚未设置位置',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Visibility(
                      visible: city != null,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: TextButton(
                        onPressed: city != null && frame.isConnected
                            ? () => _apply(context, null)
                            : null,
                        child: const Text('清除位置'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, indent: 20, endIndent: 20),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.start,
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: frame.isConnected
                      ? () => _apply(context, DemoFrame.cities.first)
                      : null,
                  icon: const Icon(Icons.my_location_rounded, size: 18),
                  label: const Text('使用当前位置'),
                ),
                TextButton.icon(
                  onPressed: frame.isConnected
                      ? () => _chooseCity(context)
                      : null,
                  icon: const Icon(Icons.location_city_outlined, size: 18),
                  label: const Text('手动选城市'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
