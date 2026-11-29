import 'dart:async';

import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/onboarding_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class _Camera extends MobileScannerPlatform {
  final events = StreamController<BarcodeCapture?>.broadcast();
  bool denied = false;
  int starts = 0;

  @override
  Stream<BarcodeCapture?> get barcodesStream => events.stream;
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();

  @override
  Future<MobileScannerViewAttributes> start(StartOptions options) async {
    starts++;
    if (denied) {
      throw const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      );
    }
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.unavailable,
      size: Size(640, 480),
    );
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
  @override
  Widget buildCameraView() =>
      const ColoredBox(key: Key('pairing-camera-feed'), color: Colors.black);
}

class _Transport extends DemoFramePairingTransport {
  int attempts = 0;
  final binding = Completer<void>();

  @override
  Future<List<PairingCandidate>> scan() async => [
    DemoFramePairingTransport.candidate,
  ];

  @override
  Future<void> pair(PairingCandidate candidate) {
    attempts++;
    return binding.future;
  }
}

void main() {
  late _Camera camera;
  late MobileScannerPlatform original;
  setUp(() {
    original = MobileScannerPlatform.instance;
    camera = _Camera();
    MobileScannerPlatform.instance = camera;
  });
  tearDown(() async {
    MobileScannerPlatform.instance = original;
    await camera.events.close();
  });

  testWidgets('camera explains denied permission and retries', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    camera.denied = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FramePairingCamera(onDetect: (_) {})),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('请允许访问摄像头后再扫码。'), findsOneWidget);
    camera.denied = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pairing-camera-feed')), findsOneWidget);
    expect(camera.starts, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('multiple QR hits start only one binding request', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final transport = _Transport();
    int successes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: DevicePairingPage(
          transport: transport,
          onPaired: () => successes++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫码'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(camera.starts, 1);
    const capture = BarcodeCapture(
      barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: '0725')],
    );
    camera.events.add(capture);
    camera.events.add(capture);
    await tester.pump();
    expect(transport.attempts, 1);
    transport.binding.complete();
    await tester.pump();
    expect(successes, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
