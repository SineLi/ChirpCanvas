import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'demo_data.dart';
import 'frame_pairing.dart';
import 'privacy_policy.dart';

class OnboardingFlow extends StatelessWidget {
  const OnboardingFlow({
    super.key,
    required this.showPairing,
    required this.onAccept,
    required this.onPaired,
    required this.onSkip,
    this.onClose,
  });

  final bool showPairing;
  final Future<void> Function(bool allowNetwork) onAccept;
  final VoidCallback? onPaired;
  final VoidCallback? onSkip;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 280),
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.035),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    ),
    layoutBuilder: (current, previous) => Stack(
      fit: StackFit.expand,
      children: [
        for (final child in previous)
          IgnorePointer(
            child: ExcludeSemantics(child: ExcludeFocus(child: child)),
          ),
        ?current,
      ],
    ),
    child: showPairing
        ? DevicePairingPage(
            onPaired: onPaired,
            onSkip: onSkip,
            onClose: onClose,
          )
        : WelcomePage(onAccept: onAccept, onClose: onClose),
  );
}

class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key, required this.onAccept, this.onClose});

  final Future<void> Function(bool allowNetwork) onAccept;
  final VoidCallback? onClose;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  bool _allowNetwork = false;
  bool _submitting = false;

  Future<void> _acceptPolicy() async {
    setState(() => _submitting = true);
    try {
      await widget.onAccept(_allowNetwork);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _showPolicy() {
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const _PrivacyPolicyPage()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _OnboardingLayout(
      title: '欢迎使用 ChirpCanvas',
      onClose: widget.onClose,
      footer: FilledButton.icon(
        onPressed: _submitting ? null : _acceptPolicy,
        icon: const Icon(Icons.check_rounded),
        label: const Text('同意隐私政策'),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              // Replace the colored surface with a bundled illustration.
              child: ColoredBox(color: theme.colorScheme.secondaryContainer),
            ),
          ),
        ),
        const SizedBox(height: 32),
        Card.outlined(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          semanticContainer: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                leading: const Icon(Icons.privacy_tip_outlined),
                title: const Text('查看隐私政策'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _submitting ? null : _showPolicy,
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.public_outlined),
                title: const Text('允许App访问网络'),
                value: _allowNetwork,
                onChanged: _submitting
                    ? null
                    : (enabled) => setState(() => _allowNetwork = enabled),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PrivacyPolicyPage extends StatelessWidget {
  const _PrivacyPolicyPage();

  @override
  Widget build(BuildContext context) => _OnboardingLayout(
    title: '隐私政策',
    showBack: true,
    children: [
      SelectableText(
        privacyPolicyText.trim(),
        style: Theme.of(context).textTheme.bodyLarge,
      ),
    ],
  );
}

enum _PairingMethod { nearby, qrCode }

class DevicePairingPage extends StatefulWidget {
  const DevicePairingPage({
    super.key,
    required this.onPaired,
    required this.onSkip,
    this.onClose,
  });

  final VoidCallback? onPaired;
  final VoidCallback? onSkip;
  final VoidCallback? onClose;

  @override
  State<DevicePairingPage> createState() => _DevicePairingPageState();
}

class _DevicePairingPageState extends State<DevicePairingPage> {
  _PairingMethod _method = _PairingMethod.nearby;
  bool _invalidCode = false;

  void _onCodeDetected(BarcodeCapture capture) {
    if (_method != _PairingMethod.qrCode || widget.onPaired == null) return;
    final codes = capture.barcodes.where(
      (code) => code.format == BarcodeFormat.qrCode,
    );
    if (codes.any((code) => code.rawValue == DemoFrame.pairingCode)) {
      widget.onPaired?.call();
    } else if (!_invalidCode && codes.isNotEmpty) {
      setState(() => _invalidCode = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final useQr = _method == _PairingMethod.qrCode;
    return _OnboardingLayout(
      title: '配对相框',
      onClose: widget.onClose,
      footer: TextButton(onPressed: widget.onSkip, child: const Text('稍后配对')),
      centeredChild: useQr
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 344),
                  child: FramePairingCamera(onDetect: _onCodeDetected),
                ),
                const SizedBox(height: 12),
                Text(
                  _invalidCode ? '未识别为相框配对码，请重试。' : '将相框上的配对二维码对准取景框。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: _invalidCode
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            )
          : null,
      children: [
        SegmentedButton<_PairingMethod>(
          segments: const [
            ButtonSegment(
              value: _PairingMethod.nearby,
              icon: Icon(Icons.bluetooth_searching_rounded),
              label: Text('蓝牙搜索'),
            ),
            ButtonSegment(
              value: _PairingMethod.qrCode,
              icon: Icon(Icons.qr_code_scanner_rounded),
              label: Text('扫码'),
            ),
          ],
          showSelectedIcon: false,
          selected: {_method},
          onSelectionChanged: widget.onPaired == null
              ? null
              : (selected) => setState(() {
                  _method = selected.single;
                  _invalidCode = false;
                }),
        ),
        if (!useQr) ...[
          const SizedBox(height: 24),
          _NearbyFramesCard(onPaired: widget.onPaired),
        ],
      ],
    );
  }
}

class _NearbyFramesCard extends StatefulWidget {
  const _NearbyFramesCard({required this.onPaired});

  final VoidCallback? onPaired;

  @override
  State<_NearbyFramesCard> createState() => _NearbyFramesCardState();
}

class _NearbyFramesCardState extends State<_NearbyFramesCard> {
  Timer? _scan;

  Timer _startDemoScan() => Timer(
    const Duration(milliseconds: 750),
    () => setState(() => _scan = null),
  );

  @override
  void initState() {
    super.initState();
    _scan = _startDemoScan();
  }

  @override
  void dispose() {
    _scan?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scanning = _scan != null;
    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      semanticContainer: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '附近设备',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
                IconButton(
                  onPressed: scanning || widget.onPaired == null
                      ? null
                      : () => setState(() => _scan = _startDemoScan()),
                  tooltip: '重新搜索',
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
          if (scanning)
            const LinearProgressIndicator()
          else
            const Divider(height: 4),
          if (scanning)
            const ListTile(
              minTileHeight: 72,
              leading: Icon(Icons.bluetooth_searching_rounded),
              title: Text('正在搜索附近设备…'),
            )
          else
            NearbyDemoFrameTile(onTap: widget.onPaired),
        ],
      ),
    );
  }
}

class _OnboardingLayout extends StatelessWidget {
  const _OnboardingLayout({
    required this.title,
    required this.children,
    this.footer,
    this.centeredChild,
    this.onClose,
    this.showBack = false,
  });

  final String title;
  final List<Widget> children;
  final Widget? footer;
  final Widget? centeredChild;
  final VoidCallback? onClose;
  final bool showBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      top: false,
      bottom: footer == null,
      child: CustomScrollView(
        primary: false,
        slivers: [
          SliverAppBar.large(
            title: Text(title),
            centerTitle: false,
            automaticallyImplyLeading: showBack,
            pinned: true,
            actions: [
              if (onClose != null)
                IconButton(
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                  tooltip: '关闭预览',
                ),
            ],
          ),
          SliverToBoxAdapter(
            child: _OnboardingWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
          if (centeredChild case final Widget child)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _OnboardingWidth(child: child),
            ),
        ],
      ),
    ),
    bottomNavigationBar: footer == null
        ? null
        : SafeArea(
            top: false,
            child: _OnboardingWidth(
              child: Align(
                heightFactor: 1,
                alignment: AlignmentDirectional.centerEnd,
                child: footer,
              ),
            ),
          ),
  );
}

class _OnboardingWidth extends StatelessWidget {
  const _OnboardingWidth({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
    child: Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: child,
      ),
    ),
  );
}
