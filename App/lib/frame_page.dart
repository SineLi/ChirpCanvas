import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'frame_controller.dart';
import 'frame_location.dart';
import 'frame_pairing.dart';
import 'onboarding_page.dart';
import 'network_access.dart';
import 'ohos_capabilities.dart';
import 'recognition_schedule_card.dart';
import 'ui.dart';

class FramePage extends StatefulWidget {
  const FramePage({
    super.key,
    required this.frame,
    this.onOpenDemoMenu,
    required this.onDarkModeChanged,
    required this.onPaired,
    required this.onLocationChanged,
  });

  final FrameController frame;
  final ValueChanged<BuildContext>? onOpenDemoMenu;
  final ValueChanged<bool> onDarkModeChanged;
  final VoidCallback onPaired;
  final ValueChanged<FrameLocation?> onLocationChanged;

  @override
  State<FramePage> createState() => _FramePageState();
}

class _FramePageState extends State<FramePage> {
  bool _connecting = false;
  bool _savingLocation = false;
  bool _clearingHistory = false;
  FrameController get frame => widget.frame;

  @override
  Widget build(BuildContext context) {
    const toolbarHeight = 64.0;
    final topPadding = MediaQuery.paddingOf(context).top;
    final network = AppNetworkAccess.of(context);
    final paired = frame.connection != FrameConnection.unpaired;
    final onConnect = _connecting ? null : _connectFrame;
    final content = PageContent(
      children: [
        if (paired)
          _PairedFrameContent(
            frame: frame,
            onConnect: onConnect,
            onRediscover: _connecting ? null : _rediscoverFrame,
            onPairAgain: _connecting
                ? null
                : () => _connectFrame(pairAgain: true),
          )
        else
          _FrameOverviewCard(
            frame: frame,
            now: DateTime.now(),
            onConnect: onConnect,
          ),
        const _SettingsSectionHeader(title: '位置与隐私'),
        if (paired) ...[
          FrameLocationCard(
            location: frame.location,
            readPhoneLocation: frame.readPhoneLocation,
            onChanged: frame.isConnected && !_savingLocation
                ? _saveLocation
                : null,
          ),
          const SizedBox(height: 8),
        ],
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
        const SizedBox(height: 8),
        Card.outlined(
          child: ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: const Text('清除本地识别记录'),
            subtitle: frame.canClearLocalHistory ? null : const Text('本地记录不可用'),
            onTap: frame.canClearLocalHistory && !_clearingHistory
                ? _clearLocalHistory
                : null,
          ),
        ),
        const _SettingsSectionHeader(title: '外观'),
        Card.outlined(
          child: SwitchListTile(
            secondary: const Icon(Icons.dark_mode_outlined),
            title: const Text('暗色模式'),
            value: Theme.of(context).brightness == Brightness.dark,
            onChanged: widget.onDarkModeChanged,
          ),
        ),
        const _SettingsSectionHeader(title: '关于'),
        Card.outlined(
          child: ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: const Text('关于 ChirpCanvas'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    AboutPage(onOpenDemoMenu: widget.onOpenDemoMenu),
              ),
            ),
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

  Future<void> _clearLocalHistory() async {
    final activeFrame = frame;
    setState(() => _clearingHistory = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('清除本地识别记录？'),
          content: const Text('此操作只清除本应用保存的识别记录，且无法撤销。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('清除记录'),
            ),
          ],
        ),
      );
      if (!mounted || frame != activeFrame || confirmed != true) return;
      await activeFrame.clearLocalHistory();
      if (mounted) showFeedback(context, '已清除本地识别记录');
    } catch (_) {
      if (mounted) showFeedback(context, '无法清除本地识别记录，请重试。');
    } finally {
      if (mounted) setState(() => _clearingHistory = false);
    }
  }

  Future<void> _saveLocation(FrameLocation? location) async {
    if (_savingLocation) return;
    setState(() => _savingLocation = true);
    try {
      final saved = await saveFrameChange(
        context,
        () => frame.setLocation(location),
      );
      if (!mounted || !saved) return;
      widget.onLocationChanged(frame.location);
      showFeedback(context, frame.location == null ? '已清除位置' : '位置已同步');
    } finally {
      if (mounted) setState(() => _savingLocation = false);
    }
  }

  Future<void> _connectFrame({bool pairAgain = false}) async {
    // 设置页的一次操作只开启一个配对页面或发起一次重连。
    if (_connecting || frame.isConnected) return;
    setState(() => _connecting = true);
    try {
      if (!pairAgain && frame.connection == FrameConnection.disconnected) {
        await frame.reconnect();
      } else {
        final paired = await _openPairing();
        if (paired != true || !mounted) return;
        widget.onPaired();
      }
      if (mounted && frame.isConnected) showFeedback(context, '相框已连接');
    } on FramePairingFailure catch (failure) {
      if (mounted) showFeedback(context, failure.message);
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<bool?> _openPairing() => Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (routeContext) => DevicePairingPage(
        transport: frame.pairingTransport,
        showBack: true,
        onPaired: () => Navigator.of(routeContext).pop(true),
      ),
    ),
  );

  Future<void> _rediscoverFrame() async {
    if (_connecting || frame.isConnected) return;
    final activeFrame = frame;
    setState(() => _connecting = true);
    try {
      final failure = await showDialog<FramePairingFailure>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _FindBoundFrameDialog(frame: activeFrame),
      );
      if (!mounted || frame != activeFrame) return;
      if (failure != null) {
        showFeedback(context, failure.message);
      } else if (frame.isConnected) {
        showFeedback(context, '已找回原来绑定的相框');
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }
}

class _FindBoundFrameDialog extends StatefulWidget {
  const _FindBoundFrameDialog({required this.frame});

  final FrameController frame;

  @override
  State<_FindBoundFrameDialog> createState() => _FindBoundFrameDialogState();
}

class _FindBoundFrameDialogState extends State<_FindBoundFrameDialog> {
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    unawaited(_findFrame());
  }

  Future<void> _findFrame() async {
    FramePairingFailure? failure;
    try {
      await widget.frame.rediscover();
    } on FramePairingFailure catch (error) {
      failure = error;
    } catch (_) {
      failure = FramePairingFailure.connectionFailed;
    }
    if (!mounted || _finished || ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _finished = true;
    Navigator.of(context).pop(failure);
  }

  void _cancel() {
    if (_finished) return;
    _finished = true;
    unawaited(widget.frame.cancelRediscovery());
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<FramePairingFailure>(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) _cancel();
    },
    child: AlertDialog(
      title: const Text('重新查找已绑定相框'),
      content: const LinearProgressIndicator(semanticsLabel: '正在查找已绑定相框'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    ),
  );
}

class _PairedFrameContent extends StatefulWidget {
  const _PairedFrameContent({
    required this.frame,
    required this.onConnect,
    required this.onRediscover,
    required this.onPairAgain,
  });

  final FrameController frame;
  final VoidCallback? onConnect;
  final VoidCallback? onRediscover;
  final VoidCallback? onPairAgain;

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
          onRediscover: widget.onRediscover,
          onPairAgain: widget.onPairAgain,
        ),
        const _SettingsSectionHeader(title: '识别设置'),
        RecognitionScheduleCard(frame: widget.frame),
      ],
    );
  }
}

const _appVersion = '0.1.0';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, this.onOpenDemoMenu});

  final ValueChanged<BuildContext>? onOpenDemoMenu;

  Future<void> _openPrivacyPolicy(BuildContext context) async {
    if (!isOhos) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const PrivacyPolicyPage()),
      );
      return;
    }

    try {
      await ohosCapabilities.invokeMethod<void>('openHostedPrivacyPolicy');
    } on PlatformException {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('暂时无法打开华为应用市场托管的隐私政策，请稍后重试。')),
      );
    }
  }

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
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onLongPress: onOpenDemoMenu == null
                      ? null
                      : () => onOpenDemoMenu!(context),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(16),
                              child: Image.asset(
                                'assets/app_icon.png',
                                width: 64,
                                height: 64,
                                filterQuality: FilterQuality.medium,
                                semanticLabel: 'ChirpCanvas 图标',
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'ChirpCanvas',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleLarge,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '版本 $_appVersion',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          '通过蓝牙连接 ChirpCanvas 鸟鸣相框，同步并查看识别记录，设置相框位置和识别时段。鸟鸣识别在相框上离线完成。',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Card.outlined(
                child: ListTile(
                  leading: const Icon(Icons.privacy_tip_outlined),
                  title: const Text('隐私政策'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _openPrivacyPolicy(context),
                ),
              ),
              Card.outlined(
                child: ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: const Text('开源许可'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'ChirpCanvas',
                    applicationVersion: _appVersion,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SliverSafeArea(
          top: false,
          sliver: SliverToBoxAdapter(child: SizedBox.shrink()),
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
    this.onRediscover,
    this.onPairAgain,
  });

  final FrameController frame;
  final DateTime now;
  final VoidCallback? onConnect;
  final VoidCallback? onRediscover;
  final VoidCallback? onPairAgain;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final paired = frame.connection != FrameConnection.unpaired;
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
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: 1,
                        child: Text(
                          paired ? frame.name : '连接相框',
                          style: theme.textTheme.titleLarge?.copyWith(
                            color: colors.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      paired
                          ? frame.connection == FrameConnection.disconnected &&
                                    frame.pairingTransport.usesDeviceChooser
                                ? '重新连接时请在浏览器选择原相框。若浏览器已更换设备标识，可重新配对。'
                                : frame.firmwareVersion.isEmpty
                                ? '等待连接以读取相框信息'
                                : '固件版本 ${frame.firmwareVersion}'
                          : canScanFrameQr
                          ? '搜索附近设备或扫描相框二维码'
                          : '搜索附近设备',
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
                  if (frame.isConnected)
                    TextButton.icon(
                      onPressed: frame.isSyncing || !frame.canSyncHistory
                          ? null
                          : frame.syncHistory,
                      icon: const Icon(Icons.sync_rounded, size: 18),
                      label: const Text('手动同步'),
                    )
                  else
                    TextButton(
                      onPressed: onConnect,
                      child: Text(
                        frame.connection == FrameConnection.pairingError
                            ? '重新配对'
                            : '重新连接',
                      ),
                    ),
                ],
              )
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: onConnect,
                  child: const Text('配对相框'),
                ),
              ),
            if (frame.canRediscover && !frame.isConnected)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: onRediscover,
                  child: const Text('重新查找已绑定相框'),
                ),
              ),
            if (frame.pairingTransport.usesDeviceChooser &&
                frame.connection == FrameConnection.disconnected)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: onPairAgain,
                  child: const Text('重新配对'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
