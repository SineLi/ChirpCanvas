import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'demo_data.dart';

class FramePairingActions extends StatelessWidget {
  const FramePairingActions({super.key, required this.onPaired});

  final VoidCallback? onPaired;

  Future<void> _searchNearby(BuildContext context) async {
    final found = await showDialog<bool>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('附近的演示相框'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, true),
            child: const NearbyDemoFrameTile(contentPadding: EdgeInsets.zero),
          ),
        ],
      ),
    );
    if (found == true && context.mounted) onPaired?.call();
  }

  Future<void> _scanCode(BuildContext context) async {
    final paired = await showDialog<bool>(
      context: context,
      builder: (_) => const _DemoCodeDialog(),
    );
    if (paired == true && context.mounted) onPaired?.call();
  }

  @override
  Widget build(BuildContext context) => OverflowBar(
    alignment: MainAxisAlignment.spaceBetween,
    overflowAlignment: OverflowBarAlignment.start,
    spacing: 8,
    children: [
      TextButton.icon(
        onPressed: onPaired == null ? null : () => _searchNearby(context),
        icon: const Icon(Icons.bluetooth_searching_rounded, size: 18),
        label: const Text('搜索附近相框'),
      ),
      TextButton.icon(
        onPressed: onPaired == null ? null : () => _scanCode(context),
        icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
        label: const Text('扫码'),
      ),
    ],
  );
}

class NearbyDemoFrameTile extends StatelessWidget {
  const NearbyDemoFrameTile({super.key, this.onTap, this.contentPadding});

  final VoidCallback? onTap;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: contentPadding,
    leading: const Icon(Icons.bluetooth_rounded),
    title: const Text(DemoFrame.demoName),
    subtitle: const Text('演示相框'),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: onTap,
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
  static Future<void> _cameraOperation = Future<void>.value();
  final _controller = MobileScannerController(
    autoStart: false,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _foreground = true;
  bool _startFailed = false;

  void _queueCameraOperation(Future<void> Function() operation) {
    _cameraOperation = _cameraOperation.then((_) => operation()).catchError((
      Object error,
      StackTrace stack,
    ) {
      if (mounted) setState(() => _startFailed = true);
    });
  }

  void _startCamera() {
    _queueCameraOperation(() async {
      if (mounted && _foreground) await _controller.start();
    });
  }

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
    if (_startFailed) return const _CameraMessage('无法启动摄像头。');
    return MobileScanner(
      controller: _controller,
      onDetect: (capture) {
        if (mounted && _foreground) widget.onDetect(capture);
      },
      placeholderBuilder: (_) => const ColoredBox(
        color: Colors.black,
        child: Center(child: CircularProgressIndicator(color: Colors.white)),
      ),
      errorBuilder: (_, error) => _CameraMessage(switch (error.errorCode) {
        MobileScannerErrorCode.permissionDenied => '请允许访问摄像头后再扫码。',
        MobileScannerErrorCode.unsupported => '找不到可用的摄像头。',
        _ => '无法启动摄像头。',
      }),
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
    );
  }
}

class _CameraMessage extends StatelessWidget {
  const _CameraMessage(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Text(message, textAlign: TextAlign.center),
      ),
    ),
  );
}

class _DemoCodeDialog extends StatefulWidget {
  const _DemoCodeDialog();

  @override
  State<_DemoCodeDialog> createState() => _DemoCodeDialogState();
}

class _DemoCodeDialogState extends State<_DemoCodeDialog> {
  String _code = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('模拟扫码'),
    content: TextField(
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(4),
      ],
      decoration: const InputDecoration(
        hintText: '输入演示配对码 ${DemoFrame.pairingCode}',
      ),
      onChanged: (value) => setState(() => _code = value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _code == DemoFrame.pairingCode
            ? () => Navigator.pop(context, true)
            : null,
        child: const Text('配对'),
      ),
    ],
  );
}
