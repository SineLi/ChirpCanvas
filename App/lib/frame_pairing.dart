import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'ohos_capabilities.dart';

bool get canScanFrameQr => isOhos || FramePairingCamera.isSupported;

enum FramePairingFailure implements Exception {
  bluetoothOff('请开启蓝牙后重新搜索。'),
  permissionDenied('请允许蓝牙权限后重试。'),
  noDevices('没有找到相框。请确认相框已通电、在附近并显示配对二维码。'),
  noRadioDevices('没有找到相框。请确认相框已通电并在附近。'),
  qrAddressUnavailable('无法通过二维码确认蓝牙地址。请在附近列表选择相框，并核对屏幕上的六位配对码。'),
  confirmationRequired('请核对相框屏幕并输入六位配对码。'),
  boundFrameNotVerified('无法确认附近设备是原来绑定的相框。已保留原绑定与识别记录。'),
  pairingReset('原相框已解除绑定。请点“重新配对”，核对相框屏幕上的六位配对码。'),
  differentBrowserDevice('浏览器返回了不同的设备标识。请重新选择原相框，或点“重新配对”。'),
  browserFrameStillBound('此相框已有绑定。请先在相框端解除绑定，待屏幕显示六位配对码后再重试。'),
  scanStopFailed('蓝牙扫描尚未停止。请重试，若仍然失败，请关闭蓝牙后重新开启。'),
  boundElsewhere('此相框已与其他客户端配对。'),
  authorizationFailed('相框授权校验失败，请重新配对。'),
  invalidConfirmationCode('相框未接受配对码，请核对六位数字后重试。'),
  selectionCanceled('已取消选择设备。'),
  connectionFailed('未能完成配对。请靠近相框后重试。'),
  unsupported(
    '当前浏览器无法使用 Web Bluetooth。请在 Android 或 Windows 的 Chrome 中通过 HTTPS 打开。',
  );

  const FramePairingFailure(this.message);
  final String message;
}

class PairingCandidate {
  const PairingCandidate(
    this.id,
    this.name, {
    this.subtitle,
    this.confirmationCode,
    this.fromQrCode = false,
  });

  final String id;
  final String name;
  final String? subtitle;
  final String? confirmationCode;
  final bool fromQrCode;
}

/// 首次引导与设置共用的配对接口。搜索和扫码应把同一相框交给同一个绑定操作。
abstract class FramePairingTransport {
  const FramePairingTransport();

  bool get needsConfirmationCode => false;
  bool get usesDeviceChooser => false;
  bool get offersQrFallback => false;

  /// 仅在独立预览中从点击直接打开浏览器选择器，展示名称后即结束。
  Future<String?> Function()? get previewBrowserChooser => null;

  Future<List<PairingCandidate>> scan();
  Future<void> cancelScan() async {}
  PairingCandidate? fromCode(String value);

  /// 绑定成功后更新同一相框控制器的会话状态，再通知页面继续。
  Future<void> pair(PairingCandidate candidate);
  Future<bool> resumePairing(
    PairingCandidate candidate, {
    required bool Function() pageIsCurrent,
  }) async => false;
  Future<void> cancelPairing() async {}
}

enum _SearchPhase { scanning, ready, connecting }

class NearbyFramesCard extends StatefulWidget {
  const NearbyFramesCard({
    super.key,
    required this.transport,
    required this.onCandidate,
    required this.connecting,
  });

  final FramePairingTransport transport;
  final ValueChanged<PairingCandidate>? onCandidate;
  final bool connecting;

  @override
  State<NearbyFramesCard> createState() => _NearbyFramesCardState();
}

class _NearbyFramesCardState extends State<NearbyFramesCard> {
  List<PairingCandidate> _candidates = const [];
  String? _message;
  bool _scanning = false;

  @override
  void dispose() {
    if (_scanning && !widget.transport.usesDeviceChooser) {
      unawaited(widget.transport.cancelScan());
    }
    super.dispose();
  }

  Future<void> _scan() async {
    if (_scanning || widget.connecting) return;
    setState(() {
      _scanning = true;
      _candidates = const [];
      _message = null;
    });
    try {
      final candidates = await widget.transport.scan();
      if (!mounted) return;
      setState(() {
        _candidates = candidates;
        _message = candidates.isEmpty && !widget.transport.usesDeviceChooser
            ? FramePairingFailure.noDevices.message
            : null;
      });
    } on FramePairingFailure catch (failure) {
      if (mounted) setState(() => _message = failure.message);
    } catch (_) {
      if (mounted) {
        setState(() => _message = FramePairingFailure.connectionFailed.message);
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _previewBrowserSelection(
    Future<String?> Function() choose,
  ) async {
    setState(() {
      _scanning = true;
      _message = null;
    });
    try {
      final name = await choose();
      if (!mounted) return;
      setState(() {
        _message = name == null
            ? '未选择设备。请确认相框已通电并处于配对状态，然后重试。'
            : '浏览器已选择「$name」。相框绑定仍需固件联调。';
      });
    } on UnsupportedError {
      if (mounted) {
        setState(() => _message = FramePairingFailure.unsupported.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _message = FramePairingFailure.permissionDenied.message);
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final previewChooser = widget.transport.previewBrowserChooser;
    final usesDeviceChooser = widget.transport.usesDeviceChooser;
    final phase = _scanning
        ? _SearchPhase.scanning
        : widget.connecting
        ? _SearchPhase.connecting
        : _SearchPhase.ready;
    final canSelect = phase == _SearchPhase.ready && widget.onCandidate != null;
    return Card.outlined(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      semanticContainer: false,
      child: Column(
        children: [
          ListTile(
            title: const Text('附近设备'),
            trailing: usesDeviceChooser || _candidates.isEmpty
                ? null
                : IconButton(
                    onPressed: canSelect ? _scan : null,
                    tooltip: '重新搜索',
                    icon: const Icon(Icons.refresh_rounded),
                  ),
          ),
          if (phase != _SearchPhase.ready)
            const LinearProgressIndicator()
          else
            const Divider(height: 4),
          if (phase == _SearchPhase.scanning)
            const ListTile(
              leading: Icon(Icons.bluetooth_searching_rounded),
              title: Text('正在搜索附近设备…'),
            )
          else if (phase == _SearchPhase.connecting)
            const ListTile(title: Text('正在连接并配对…'))
          else ...[
            if (_message case final String message)
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: Text(message),
              ),
            if (usesDeviceChooser || _candidates.isEmpty)
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.tonalIcon(
                  onPressed: canSelect ? _scan : null,
                  icon: const Icon(Icons.bluetooth_searching_rounded),
                  label: const Text('搜索附近相框'),
                ),
              ),
            if (!usesDeviceChooser && previewChooser != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.tonalIcon(
                  onPressed: canSelect
                      ? () => _previewBrowserSelection(previewChooser)
                      : null,
                  icon: const Icon(Icons.bluetooth_searching_rounded),
                  label: const Text('预览浏览器设备选择'),
                ),
              ),
            if (_message == null || previewChooser != null)
              for (final candidate in _candidates)
                _candidateTile(candidate, canSelect),
            if (widget.transport.offersQrFallback &&
                _candidates.map((candidate) => candidate.name).toSet().length <
                    _candidates.length)
              const ListTile(title: Text('若无法区分附近相框，请只保留目标相框通电并靠近，再重新搜索。')),
          ],
        ],
      ),
    );
  }

  Widget _candidateTile(PairingCandidate candidate, bool enabled) => ListTile(
    leading: const Icon(Icons.bluetooth_rounded),
    title: Text(candidate.name),
    subtitle: candidate.subtitle == null ? null : Text(candidate.subtitle!),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: enabled ? () => widget.onCandidate?.call(candidate) : null,
  );
}

class FramePairingCamera extends StatelessWidget {
  const FramePairingCamera({super.key, required this.onDetect});

  final ValueChanged<BarcodeCapture> onDetect;

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 1,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: isSupported
          ? _LivePairingCamera(onDetect: onDetect)
          : const _CameraMessage('当前平台暂不支持扫码。'),
    ),
  );
}

class _LivePairingCamera extends StatefulWidget {
  const _LivePairingCamera({required this.onDetect});

  final ValueChanged<BarcodeCapture> onDetect;

  @override
  State<_LivePairingCamera> createState() => _LivePairingCameraState();
}

class _LivePairingCameraState extends State<_LivePairingCamera>
    with WidgetsBindingObserver {
  // The platform scanner is shared. Finish a pending start or shutdown before
  // another preview opens, including when the user quickly switches modes.
  static Future<void>? _cameraOperation;
  final _controller = MobileScannerController(
    autoStart: false,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _foreground = true;
  MobileScannerErrorCode? _startupError;

  void _queueCameraOperation(Future<void> Function() operation) {
    final operationDone = (_cameraOperation ?? Future<void>.value()).then((
      _,
    ) async {
      try {
        await operation();
      } catch (error) {
        debugPrint('Camera cleanup failed: $error');
      }
    });
    _cameraOperation = operationDone;
    unawaited(
      operationDone.then((_) {
        if (identical(_cameraOperation, operationDone)) _cameraOperation = null;
      }),
    );
  }

  void _startCamera() {
    _queueCameraOperation(() async {
      if (!mounted || !_foreground) return;
      if (_startupError != null) setState(() => _startupError = null);
      try {
        await _controller.start();
      } on MobileScannerException catch (error) {
        if (mounted) setState(() => _startupError = error.errorCode);
      } catch (_) {
        if (mounted) {
          setState(() => _startupError = MobileScannerErrorCode.genericError);
        }
      }
    });
  }

  Widget _cameraError(MobileScannerErrorCode error) =>
      _CameraMessage(switch (error) {
        MobileScannerErrorCode.permissionDenied => '请允许访问摄像头后再扫码。',
        MobileScannerErrorCode.unsupported => '找不到可用的摄像头。',
        _ => '无法启动摄像头。',
      }, onRetry: _startCamera);

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    binding.addPostFrameCallback((_) {
      if (mounted) _startCamera();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _startCamera();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _queueCameraOperation(_controller.stop);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _queueCameraOperation(() async {
      try {
        await _controller.stop();
      } finally {
        await _controller.dispose();
      }
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
          controller: _controller,
          onDetect: (capture) {
            if (mounted && _foreground) widget.onDetect(capture);
          },
          placeholderBuilder: (_) => const ColoredBox(
            color: Colors.black,
            child: Center(
              child: CircularProgressIndicator(color: Colors.white),
            ),
          ),
          errorBuilder: (_, error) => _cameraError(error.errorCode),
          overlayBuilder: (_, _) => Center(
            child: FractionallySizedBox(
              widthFactor: 0.65,
              heightFactor: 0.65,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white70, width: 2),
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
        ),
        if (_startupError case final error?) _cameraError(error),
      ],
    );
  }
}

class _CameraMessage extends StatelessWidget {
  const _CameraMessage(this.message, {this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    ),
  );
}
