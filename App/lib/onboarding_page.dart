import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'frame_location.dart';
import 'frame_pairing.dart';
import 'ohos_capabilities.dart';
import 'privacy_policy.dart';
import 'ui.dart';
import 'welcome_illustration.dart';

enum OnboardingStep { welcome, pairing, location }

class OnboardingFlow extends StatelessWidget {
  const OnboardingFlow({
    super.key,
    required this.step,
    required this.transport,
    required this.onAccept,
    required this.onPaired,
    required this.onSkip,
    this.location,
    this.readPhoneLocation,
    this.useDemoLocation = false,
    this.onLocationChanged,
    this.onLocationDone,
    this.onClose,
  });

  final OnboardingStep step;
  final FramePairingTransport transport;
  final FrameLocation? location;
  final ReadPhoneLocation? readPhoneLocation;
  final bool useDemoLocation;
  final FutureOr<void> Function(FrameLocation?)? onLocationChanged;
  final VoidCallback? onLocationDone;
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
    child: switch (step) {
      OnboardingStep.welcome => WelcomePage(
        onAccept: onAccept,
        onClose: onClose,
      ),
      OnboardingStep.pairing => DevicePairingPage(
        transport: transport,
        onPaired: onPaired,
        onSkip: onSkip,
        onClose: onClose,
      ),
      OnboardingStep.location => _LocationSetupPage(
        location: location,
        readPhoneLocation: readPhoneLocation,
        useDemoLocation: useDemoLocation,
        onChanged: onLocationChanged,
        onDone: onLocationDone,
        onClose: onClose,
      ),
    },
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
    ).push<void>(MaterialPageRoute(builder: (_) => const PrivacyPolicyPage()));
  }

  @override
  Widget build(BuildContext context) {
    return _OnboardingLayout(
      title: '欢迎使用 ChirpCanvas',
      onClose: widget.onClose,
      footer: FilledButton.icon(
        onPressed: _submitting ? null : _acceptPolicy,
        icon: const Icon(Icons.check_rounded),
        label: const Text('同意隐私政策'),
      ),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12),
          child: WelcomeIllustration(),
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

class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key});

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

class _LocationSetupPage extends StatelessWidget {
  const _LocationSetupPage({
    required this.location,
    required this.readPhoneLocation,
    required this.useDemoLocation,
    required this.onChanged,
    required this.onDone,
    required this.onClose,
  });

  final FrameLocation? location;
  final ReadPhoneLocation? readPhoneLocation;
  final bool useDemoLocation;
  final FutureOr<void> Function(FrameLocation?)? onChanged;
  final VoidCallback? onDone;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => _OnboardingLayout(
    title: '设置相框位置',
    onClose: onClose,
    footer: FilledButton(
      onPressed: onDone,
      child: Text(location == null ? '跳过位置' : '完成'),
    ),
    children: [
      FrameLocationCard(
        location: location,
        readPhoneLocation: readPhoneLocation,
        useDemoLocation: useDemoLocation,
        onChanged: onChanged == null
            ? null
            : (value) => saveFrameChange(context, () => onChanged!(value)),
        margin: EdgeInsets.zero,
      ),
    ],
  );
}

enum _PairingMethod { nearby, qrCode }

class DevicePairingPage extends StatefulWidget {
  const DevicePairingPage({
    super.key,
    required this.onPaired,
    required this.transport,
    this.onSkip,
    this.onClose,
    this.showBack = false,
  });

  final VoidCallback? onPaired;
  final VoidCallback? onSkip;
  final VoidCallback? onClose;
  final bool showBack;
  final FramePairingTransport transport;

  @override
  State<DevicePairingPage> createState() => _DevicePairingPageState();
}

class _DevicePairingPageState extends State<DevicePairingPage> {
  _PairingMethod _method = _PairingMethod.nearby;
  bool _connecting = false;
  bool _scanningQr = false;
  String? _failure;

  Future<void> _pair(PairingCandidate candidate) async {
    if (_connecting || widget.onPaired == null) return;
    setState(() {
      _connecting = true;
      _failure = null;
    });
    String? error;
    try {
      await widget.transport.pair(candidate);
    } on FramePairingFailure catch (failure) {
      error = failure.message;
    } catch (_) {
      error = FramePairingFailure.connectionFailed.message;
    }
    if (!mounted) return;
    if (error == null) {
      widget.onPaired?.call();
    } else {
      setState(() {
        _connecting = false;
        _failure = error;
      });
    }
  }

  void _onCodeDetected(BarcodeCapture capture) {
    for (final code in capture.barcodes) {
      if (code.format == BarcodeFormat.qrCode && code.rawValue != null) {
        if (_acceptCode(code.rawValue!)) return;
      }
    }
  }

  bool _acceptCode(String code) {
    if (!mounted || _connecting || _method != _PairingMethod.qrCode) {
      return false;
    }
    final candidate = widget.transport.fromCode(code);
    if (candidate == null) {
      if (_failure == null) setState(() => _failure = '未识别为相框配对码，请重试。');
      return false;
    }
    unawaited(_pair(candidate));
    return true;
  }

  Future<void> _openSystemScanner() async {
    if (_scanningQr || _connecting || widget.onPaired == null) return;
    setState(() {
      _scanningQr = true;
      _failure = null;
    });
    String? code;
    String? failure;
    try {
      code = await ohosCapabilities.invokeMethod<String>('scanQrCode');
      if (code == null) failure = '已取消扫码。';
    } on PlatformException {
      failure = '系统扫码不可用，请使用蓝牙搜索。';
    } on MissingPluginException {
      failure = '系统扫码不可用，请使用蓝牙搜索。';
    } finally {
      if (mounted) {
        setState(() {
          _scanningQr = false;
          _failure = failure;
        });
      }
    }
    if (code != null) _acceptCode(code);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // 绑定可能已经落盘，等待设备回执后再继续或退出流程。
    canPop: !_connecting,
    child: _buildPairingLayout(context),
  );

  Widget _buildPairingLayout(BuildContext context) {
    final theme = Theme.of(context);
    final useQr = _method == _PairingMethod.qrCode;
    final canScan = canScanFrameQr;
    return _OnboardingLayout(
      title: '配对相框',
      onClose: _connecting ? null : widget.onClose,
      showBack: widget.showBack,
      footer: widget.onSkip == null
          ? null
          : TextButton(
              onPressed: _connecting ? null : widget.onSkip,
              child: const Text('稍后配对'),
            ),
      centeredChild: useQr
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 344),
                  child: _connecting
                      ? const AspectRatio(
                          aspectRatio: 1,
                          child: Card.filled(
                            child: Center(
                              child: CircularProgressIndicator(
                                semanticsLabel: '正在连接并配对',
                              ),
                            ),
                          ),
                        )
                      : isOhos
                      ? FilledButton.tonalIcon(
                          onPressed: _scanningQr || widget.onPaired == null
                              ? null
                              : _openSystemScanner,
                          icon: const Icon(Icons.qr_code_scanner_rounded),
                          label: Text(_scanningQr ? '正在扫码…' : '打开系统扫码'),
                        )
                      : FramePairingCamera(onDetect: _onCodeDetected),
                ),
                const SizedBox(height: 12),
                if (canScan)
                  Text(
                    _failure ??
                        (_connecting
                            ? '正在连接并配对…'
                            : isOhos
                            ? '使用系统扫码识别相框的配对二维码。'
                            : '将相框上的配对二维码对准取景框。'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: _failure != null
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            )
          : null,
      children: [
        if (canScan)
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
            onSelectionChanged:
                _connecting || _scanningQr || widget.onPaired == null
                ? null
                : (selected) => setState(() {
                    _method = selected.single;
                    _failure = null;
                  }),
          ),
        if (!useQr) ...[
          const SizedBox(height: 24),
          if (_failure case final String failure)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                failure,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          NearbyFramesCard(
            transport: widget.transport,
            onCandidate: widget.onPaired == null ? null : _pair,
            connecting: _connecting,
          ),
        ],
      ],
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
