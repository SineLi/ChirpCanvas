import 'dart:async';

import 'package:flutter/foundation.dart';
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

class OnboardingFlow extends StatefulWidget {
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
  State<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends State<OnboardingFlow> {
  final ScrollController _scrollController = ScrollController();
  bool _allowNetwork = false;
  bool _submittingWelcome = false;
  bool _pairingBusy = false;
  bool _pairingSucceeded = false;
  Timer? _pairingSuccessTimer;
  bool _locationCelebrating = false;
  Timer? _locationCelebrationTimer;

  @override
  void didUpdateWidget(covariant OnboardingFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.step != oldWidget.step) {
      _pairingSuccessTimer?.cancel();
      _locationCelebrationTimer?.cancel();
      _submittingWelcome = false;
      _pairingBusy = false;
      _pairingSucceeded = false;
      _locationCelebrating = false;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _pairingSuccessTimer?.cancel();
    _locationCelebrationTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  OobeAnimationPhase get _currentPhase => switch (widget.step) {
    OnboardingStep.welcome => OobeAnimationPhase.welcome,
    OnboardingStep.pairing =>
      _pairingSucceeded
          ? OobeAnimationPhase.pairingSuccess
          : OobeAnimationPhase.pairing,
    OnboardingStep.location =>
      _locationCelebrating
          ? OobeAnimationPhase.locationOutro
          : OobeAnimationPhase.location,
  };

  Future<void> _acceptWelcome() async {
    if (_submittingWelcome) return;
    setState(() => _submittingWelcome = true);
    try {
      await widget.onAccept(_allowNetwork);
    } finally {
      if (mounted) setState(() => _submittingWelcome = false);
    }
  }

  Future<void> _declineWelcome() async {
    if (widget.onClose != null) {
      widget.onClose!();
      return;
    }
    await _showDeclinePolicyDialog(context);
  }

  void _handlePaired() {
    final onPaired = widget.onPaired;
    if (onPaired == null) return;
    if (OobeIllustration.supportsLiveAnimation &&
        !MediaQuery.disableAnimationsOf(context)) {
      setState(() => _pairingSucceeded = true);
      _pairingSuccessTimer?.cancel();
      _pairingSuccessTimer = Timer(const Duration(milliseconds: 1600), () {
        if (mounted) widget.onPaired?.call();
      });
      return;
    }
    onPaired();
  }

  void _completeLocation() {
    final onDone = widget.onLocationDone;
    if (onDone == null) return;
    if (_locationCelebrating) {
      _locationCelebrationTimer?.cancel();
      onDone();
      return;
    }
    if (widget.location != null &&
        OobeIllustration.supportsLiveAnimation &&
        !MediaQuery.disableAnimationsOf(context)) {
      setState(() => _locationCelebrating = true);
      _locationCelebrationTimer = Timer(const Duration(milliseconds: 4200), () {
        if (mounted) widget.onLocationDone?.call();
      });
      return;
    }
    onDone();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 280);
    final stepTitle = switch (widget.step) {
      OnboardingStep.welcome => '欢迎使用 ChirpCanvas',
      OnboardingStep.pairing => '配对相框',
      OnboardingStep.location => '设置相框位置',
    };
    final locked = _pairingBusy || _locationCelebrating;
    final footer = switch (widget.step) {
      OnboardingStep.welcome => Wrap(
        key: const ValueKey(OnboardingStep.welcome),
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (!isOhos)
            TextButton(
              onPressed: _submittingWelcome ? null : _declineWelcome,
              child: const Text('暂不同意'),
            ),
          FilledButton.icon(
            onPressed: _submittingWelcome ? null : _acceptWelcome,
            icon: Icon(
              isOhos ? Icons.arrow_forward_rounded : Icons.check_rounded,
            ),
            label: Text(isOhos ? '继续' : '同意并继续'),
          ),
        ],
      ),
      OnboardingStep.pairing =>
        widget.onSkip == null
            ? const SizedBox.shrink(key: ValueKey(OnboardingStep.pairing))
            : TextButton(
                key: const ValueKey(OnboardingStep.pairing),
                onPressed: _pairingBusy ? null : widget.onSkip,
                child: const Text('稍后配对'),
              ),
      OnboardingStep.location => FilledButton(
        key: const ValueKey(OnboardingStep.location),
        onPressed: widget.onLocationDone == null ? null : _completeLocation,
        child: Text(
          _locationCelebrating
              ? '立即进入'
              : widget.location == null
              ? '跳过位置'
              : '完成',
        ),
      ),
    };

    return PopScope(
      canPop: !locked,
      child: _OnboardingLayout(
        title: stepTitle,
        scrollController: _scrollController,
        onClose: locked ? null : widget.onClose,
        footer: AnimatedSwitcher(duration: duration, child: footer),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: OobeIllustration(phase: _currentPhase),
          ),
          AnimatedSwitcher(
            duration: duration,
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
              alignment: Alignment.topCenter,
              children: [
                for (final child in previous)
                  IgnorePointer(
                    child: ExcludeSemantics(child: ExcludeFocus(child: child)),
                  ),
                ?current,
              ],
            ),
            child: switch (widget.step) {
              OnboardingStep.welcome => KeyedSubtree(
                key: const ValueKey(OnboardingStep.welcome),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 32),
                    _WelcomePolicyCard(
                      allowNetwork: _allowNetwork,
                      submitting: _submittingWelcome,
                      onNetworkChanged: (enabled) =>
                          setState(() => _allowNetwork = enabled),
                    ),
                  ],
                ),
              ),
              OnboardingStep.pairing => KeyedSubtree(
                key: const ValueKey(OnboardingStep.pairing),
                child: Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: DevicePairingPage(
                    embedded: true,
                    transport: widget.transport,
                    onPaired: widget.onPaired == null ? null : _handlePaired,
                    onBusyChanged: (busy) {
                      if (mounted) {
                        setState(() => _pairingBusy = busy);
                      }
                    },
                  ),
                ),
              ),
              OnboardingStep.location => KeyedSubtree(
                key: const ValueKey(OnboardingStep.location),
                child: Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: _LocationSetupBody(
                    location: widget.location,
                    readPhoneLocation: widget.readPhoneLocation,
                    useDemoLocation: widget.useDemoLocation,
                    onChanged: _locationCelebrating
                        ? null
                        : widget.onLocationChanged,
                  ),
                ),
              ),
            },
          ),
        ],
      ),
    );
  }
}

Future<void> _showDeclinePolicyDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (dialogContext) => AlertDialog(
    title: const Text('暂不使用 ChirpCanvas？'),
    content: const Text('同意隐私政策后才能继续使用本应用。'),
    actions: [
      if (kIsWeb)
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('知道了'),
        )
      else ...[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('返回阅读'),
        ),
        TextButton(
          onPressed: () {
            Navigator.of(dialogContext).pop();
            unawaited(SystemNavigator.pop());
          },
          child: const Text('退出应用'),
        ),
      ],
    ],
  ),
);

class _WelcomePolicyCard extends StatelessWidget {
  const _WelcomePolicyCard({
    required this.allowNetwork,
    required this.submitting,
    required this.onNetworkChanged,
  });

  final bool allowNetwork;
  final bool submitting;
  final ValueChanged<bool> onNetworkChanged;

  @override
  Widget build(BuildContext context) => Card.outlined(
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    semanticContainer: false,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!isOhos) ...[
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('隐私政策'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: submitting
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const PrivacyPolicyPage(),
                    ),
                  ),
          ),
          const Divider(height: 1),
        ],
        SwitchListTile(
          secondary: const Icon(Icons.public_outlined),
          title: const Text('允许App访问网络'),
          value: allowNetwork,
          onChanged: submitting ? null : onNetworkChanged,
        ),
      ],
    ),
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

  Future<void> _declinePolicy() async {
    if (widget.onClose != null) {
      widget.onClose!();
      return;
    }
    await _showDeclinePolicyDialog(context);
  }

  @override
  Widget build(BuildContext context) {
    return _OnboardingLayout(
      title: '欢迎使用 ChirpCanvas',
      onClose: widget.onClose,
      footer: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (!isOhos)
            TextButton(
              onPressed: _submitting ? null : _declinePolicy,
              child: const Text('暂不同意'),
            ),
          FilledButton.icon(
            onPressed: _submitting ? null : _acceptPolicy,
            icon: Icon(
              isOhos ? Icons.arrow_forward_rounded : Icons.check_rounded,
            ),
            label: Text(isOhos ? '继续' : '同意并继续'),
          ),
        ],
      ),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12),
          child: WelcomeIllustration(),
        ),
        const SizedBox(height: 32),
        _WelcomePolicyCard(
          allowNetwork: _allowNetwork,
          submitting: _submitting,
          onNetworkChanged: (enabled) =>
              setState(() => _allowNetwork = enabled),
        ),
      ],
    );
  }
}

class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key, this.document});

  final LegalDocument? document;

  @override
  Widget build(BuildContext context) =>
      LegalDocumentPage(document: document ?? privacyPolicyDocument);
}

class LegalDocumentPage extends StatelessWidget {
  const LegalDocumentPage({super.key, required this.document});

  final LegalDocument document;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bodyStyle = theme.textTheme.bodyMedium?.copyWith(height: 1.7);
    return _OnboardingLayout(
      title: document.title,
      showBack: true,
      children: [
        SelectionArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card.filled(
                margin: EdgeInsets.zero,
                color: colors.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, item)
                          in document.metadata.indexed) ...[
                        if (index > 0) const SizedBox(height: 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 108,
                              child: Text(
                                item.label,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                item.value,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (document.intro case final intro?) ...[
                const SizedBox(height: 20),
                Text(
                  intro,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.65),
                ),
              ],
              for (final section in document.sections) ...[
                const SizedBox(height: 24),
                Semantics(
                  header: true,
                  child: Text(
                    section.heading,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                for (final (index, paragraph)
                    in section.paragraphs.indexed) ...[
                  if (index > 0) const SizedBox(height: 12),
                  Text(paragraph, style: bodyStyle),
                ],
              ],
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );
  }
}

class _LocationSetupBody extends StatelessWidget {
  const _LocationSetupBody({
    required this.location,
    required this.readPhoneLocation,
    required this.useDemoLocation,
    required this.onChanged,
  });

  final FrameLocation? location;
  final ReadPhoneLocation? readPhoneLocation;
  final bool useDemoLocation;
  final FutureOr<void> Function(FrameLocation?)? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '位置信息仅用于计算日出日落时间，可手动选择城市或跳过',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 16),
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
    this.embedded = false,
    this.onBusyChanged,
  });

  final VoidCallback? onPaired;
  final VoidCallback? onSkip;
  final VoidCallback? onClose;
  final bool showBack;
  final bool embedded;
  final ValueChanged<bool>? onBusyChanged;
  final FramePairingTransport transport;

  @override
  State<DevicePairingPage> createState() => _DevicePairingPageState();
}

class _DevicePairingPageState extends State<DevicePairingPage> {
  _PairingMethod _method = _PairingMethod.nearby;
  bool _connecting = false;
  bool _scanningQr = false;
  String? _failure;

  bool get _busy => _connecting || _scanningQr;

  @override
  void dispose() {
    if (_connecting) unawaited(widget.transport.cancelPairing());
    super.dispose();
  }

  Future<void> _pair(PairingCandidate candidate) async {
    if (_busy || widget.onPaired == null) return;
    setState(() {
      _connecting = true;
      _failure = null;
    });
    widget.onBusyChanged?.call(true);
    try {
      if (widget.transport.needsConfirmationCode &&
          candidate.confirmationCode == null) {
        if (await widget.transport.resumePairing(
          candidate,
          pageIsCurrent: () => mounted,
        )) {
          if (mounted) widget.onPaired?.call();
          return;
        }
        if (!mounted) return;
        final code = await _requestConfirmationCode();
        if (!mounted) return;
        if (code == null) {
          setState(() => _connecting = false);
          widget.onBusyChanged?.call(false);
          return;
        }
        candidate = PairingCandidate(
          candidate.id,
          candidate.name,
          subtitle: candidate.subtitle,
          confirmationCode: code,
          fromQrCode: candidate.fromQrCode,
        );
      }
      await widget.transport.pair(candidate);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _failure = failure is FramePairingFailure
            ? failure.message
            : FramePairingFailure.connectionFailed.message;
        if (candidate.fromQrCode && widget.transport.offersQrFallback) {
          _method = _PairingMethod.nearby;
        }
      });
      widget.onBusyChanged?.call(false);
      return;
    }
    if (mounted) widget.onPaired?.call();
  }

  Future<String?> _requestConfirmationCode() => showDialog<String>(
    context: context,
    builder: (_) => const _PairingCodeDialog(),
  );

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
    if (_busy || widget.onPaired == null) return;
    setState(() {
      _scanningQr = true;
      _failure = null;
    });
    widget.onBusyChanged?.call(true);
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
        if (code == null || !_acceptCode(code)) {
          if (widget.transport.offersQrFallback) {
            setState(() => _method = _PairingMethod.nearby);
          }
          widget.onBusyChanged?.call(false);
        }
      }
    }
  }

  Widget _buildQrScanner(ThemeData theme) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 344),
        child: _connecting
            ? const AspectRatio(
                aspectRatio: 1,
                child: Card.filled(
                  child: Center(
                    child: CircularProgressIndicator(semanticsLabel: '正在连接并配对'),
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
      if (canScanFrameQr)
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
  );

  List<Widget> _buildPairingControls(ThemeData theme, {required bool useQr}) =>
      [
        if (canScanFrameQr && !widget.transport.usesDeviceChooser)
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
            onSelectionChanged: _busy || widget.onPaired == null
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
          if (widget.transport.offersQrFallback)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('选择相框后，请核对相框屏幕并输入六位配对码。'),
            ),
        ],
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final useQr = canScanFrameQr && _method == _PairingMethod.qrCode;
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ..._buildPairingControls(theme, useQr: useQr),
          if (useQr) ...[
            const SizedBox(height: 24),
            Center(child: _buildQrScanner(theme)),
          ],
        ],
      );
    }
    return PopScope(
      // 绑定可能已经落盘，等待设备回执后再继续或退出流程。
      canPop: !_busy,
      child: _OnboardingLayout(
        title: '配对相框',
        onClose: _busy ? null : widget.onClose,
        showBack: widget.showBack,
        footer: widget.onSkip == null
            ? null
            : TextButton(
                onPressed: _busy ? null : widget.onSkip,
                child: const Text('稍后配对'),
              ),
        centeredChild: useQr ? _buildQrScanner(theme) : null,
        children: _buildPairingControls(theme, useQr: useQr),
      ),
    );
  }
}

class _OnboardingLayout extends StatelessWidget {
  const _OnboardingLayout({
    required this.title,
    required this.children,
    this.scrollController,
    this.footer,
    this.centeredChild,
    this.onClose,
    this.showBack = false,
  });

  final String title;
  final List<Widget> children;
  final ScrollController? scrollController;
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
        controller: scrollController,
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

class _PairingCodeDialog extends StatefulWidget {
  const _PairingCodeDialog();

  @override
  State<_PairingCodeDialog> createState() => _PairingCodeDialogState();
}

class _PairingCodeDialogState extends State<_PairingCodeDialog> {
  static const _length = 6;
  String _code = '';

  void _submit(String code) {
    if (code.length == _length) Navigator.pop(context, code);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      title: const Text('输入相框配对码'),
      content: SizedBox(
        width: 292,
        child: Stack(
          children: [
            ExcludeSemantics(
              child: Row(
                spacing: 6,
                children: [
                  for (var index = 0; index < _length; index++)
                    Expanded(
                      child: Container(
                        height: 50,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: index == _code.length
                                ? colors.primary
                                : colors.outlineVariant,
                            width: index == _code.length ? 2 : 1,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          index < _code.length ? _code[index] : '',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // One editor preserves the platform keyboard, paste, and selection.
            Positioned.fill(
              child: Semantics(
                label: '六位配对码',
                child: TextField(
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  enableSuggestions: false,
                  showCursor: false,
                  style: const TextStyle(color: Colors.transparent),
                  decoration: const InputDecoration.collapsed(hintText: ''),
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(_length),
                  ],
                  onChanged: (value) => setState(() => _code = value),
                  onSubmitted: _submit,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _code.length == _length ? () => _submit(_code) : null,
          child: const Text('配对'),
        ),
      ],
    );
  }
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
