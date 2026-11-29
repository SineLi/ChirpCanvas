import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'demo_data.dart';
import 'web_bluetooth.dart';

enum FramePairingFailure implements Exception {
  bluetoothOff('请开启蓝牙后重新搜索。'),
  permissionDenied('请允许蓝牙权限后重试。'),
  noDevices('没有找到相框。请确认相框已通电、在附近并显示配对二维码。'),
  boundElsewhere('此相框已与其他客户端配对。若要换绑，请在相框上长按恢复出厂，这会清除相框上的数据。'),
  connectionFailed('未能完成配对。请靠近相框后重试。'),
  unsupported(
    '当前浏览器无法使用 Web Bluetooth。请在 Android 或 Windows 的 Chrome 中通过 HTTPS 打开。',
  );

  const FramePairingFailure(this.message);
  final String message;
}

class PairingCandidate {
  const PairingCandidate(this.id, this.name);

  final String id;
  final String name;
}

/// Transport boundary shared by onboarding and settings.
abstract class FramePairingTransport {
  const FramePairingTransport();

  Future<List<PairingCandidate>> scan();
  PairingCandidate? fromCode(String value);
  Future<void> pair(PairingCandidate candidate);
}

class DemoFramePairingTransport extends FramePairingTransport {
  const DemoFramePairingTransport();

  static const candidate = PairingCandidate('demo-frame', DemoFrame.demoName);

  @override
  Future<List<PairingCandidate>> scan() async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
    return const [candidate];
  }

  @override
  PairingCandidate? fromCode(String value) =>
      value == DemoFrame.pairingCode ? candidate : null;

  @override
  Future<void> pair(PairingCandidate candidate) async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (candidate.id != DemoFramePairingTransport.candidate.id) {
      throw FramePairingFailure.connectionFailed;
    }
  }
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
  void initState() {
    super.initState();
    if (!kIsWeb) _scan();
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _message = null;
    });
    try {
      final candidates = await widget.transport.scan();
      if (!mounted) return;
      setState(() {
        _candidates = candidates;
        _message = candidates.isEmpty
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

  Future<void> _chooseInBrowser() async {
    setState(() {
      _scanning = true;
      _message = null;
    });
    try {
      final name = await selectBrowserFrame();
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
            trailing: kIsWeb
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
            ListTile(
              leading: const Icon(Icons.bluetooth_searching_rounded),
              title: Text(kIsWeb ? '等待浏览器选择设备…' : '正在搜索附近设备…'),
            )
          else if (phase == _SearchPhase.connecting)
            const ListTile(title: Text('正在连接并配对…'))
          else ...[
            if (_message case final String message)
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: Text(message),
              )
            else if (!kIsWeb)
              for (final candidate in _candidates)
                _candidateTile(candidate, canSelect),
            if (kIsWeb) ...[
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.tonalIcon(
                  onPressed: canSelect ? _chooseInBrowser : null,
                  icon: const Icon(Icons.bluetooth_searching_rounded),
                  label: const Text('在浏览器中选择相框'),
                ),
              ),
              if (widget.transport is DemoFramePairingTransport)
                _candidateTile(DemoFramePairingTransport.candidate, canSelect),
            ],
          ],
        ],
      ),
    );
  }

  Widget _candidateTile(PairingCandidate candidate, bool enabled) => ListTile(
    leading: const Icon(Icons.bluetooth_rounded),
    title: Text(candidate.name),
    subtitle: candidate.id == DemoFramePairingTransport.candidate.id
        ? const Text('演示相框')
        : null,
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: enabled ? () => widget.onCandidate?.call(candidate) : null,
  );
}

class FramePairingCamera extends StatelessWidget {
  const FramePairingCamera({super.key, required this.onDetect});

  final ValueChanged<BarcodeCapture> onDetect;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 1,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: kIsWeb || defaultTargetPlatform == TargetPlatform.android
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
