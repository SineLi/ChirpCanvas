import 'dart:async';

import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/ohos_capabilities.dart';
import 'package:chirpcanvas/onboarding_page.dart';
import 'package:chirpcanvas/privacy_policy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  _Transport({super.onPaired});

  int attempts = 0;
  int searches = 0;
  final binding = Completer<void>();

  @override
  Future<List<PairingCandidate>> scan() async {
    searches++;
    return [DemoFramePairingTransport.candidate];
  }

  @override
  Future<void> pair(PairingCandidate candidate) async {
    attempts++;
    await binding.future;
    onPaired?.call();
  }
}

class _InjectedFrame extends DemoFrame {
  late final transport = _Transport(onPaired: connect);

  @override
  FramePairingTransport get pairingTransport => transport;
  int reconnects = 0;
  final allowReconnect = Completer<void>();

  @override
  Future<void> reconnect() async {
    reconnects++;
    await allowReconnect.future;
    await super.reconnect();
  }
}

class _BrowserCodeTransport extends _Transport {
  String? code;

  @override
  bool get usesDeviceChooser => true;

  @override
  bool get needsConfirmationCode => true;

  @override
  Future<void> pair(PairingCandidate candidate) {
    code = candidate.confirmationCode;
    return super.pair(candidate);
  }
}

class _ScannedCodeTransport extends _Transport {
  PairingCandidate? received;

  @override
  bool get needsConfirmationCode => true;

  @override
  PairingCandidate? fromCode(String value) => const PairingCandidate(
    '11:22:33:44:55:66',
    'ChirpCanvas',
    confirmationCode: '012345',
  );

  @override
  Future<void> pair(PairingCandidate candidate) {
    received = candidate;
    return super.pair(candidate);
  }
}

class _OhosFallbackTransport extends _ScannedCodeTransport {
  @override
  bool get offersQrFallback => true;

  @override
  Future<List<PairingCandidate>> scan() async => const [
    PairingCandidate('target', 'ChirpCanvas-AAAA'),
    PairingCandidate('neighbor', 'ChirpCanvas-AAAA'),
  ];

  @override
  PairingCandidate fromCode(String value) => const PairingCandidate(
    '11:22:33:44:55:66',
    'ChirpCanvas',
    confirmationCode: '012345',
    fromQrCode: true,
  );

  @override
  Future<void> pair(PairingCandidate candidate) async {
    if (candidate.fromQrCode) throw FramePairingFailure.qrAddressUnavailable;
    await super.pair(candidate);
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

  testWidgets('browser discovery starts on click and shows the six digits', (
    tester,
  ) async {
    final transport = _BrowserCodeTransport();
    await tester.pumpWidget(
      MaterialApp(
        home: DevicePairingPage(transport: transport, onPaired: () {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(transport.searches, 0);
    await tester.tap(find.text('搜索附近相框'));
    await tester.pumpAndSettle();
    expect(transport.searches, 1);
    await tester.tap(find.text(DemoFramePairingTransport.candidate.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isFalse);
    final submit = find.widgetWithText(FilledButton, '配对');
    await tester.enterText(field, '012');
    await tester.pump();
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.enterText(field, '012345');
    await tester.pump();
    for (final digit in '012345'.split('')) {
      expect(find.text(digit), findsOneWidget);
    }
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(transport.code, '012345');
    transport.binding.complete();
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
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

  testWidgets('a scanned confirmation code goes to binding without re-entry', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final transport = _ScannedCodeTransport();
    await tester.pumpWidget(
      MaterialApp(
        home: DevicePairingPage(transport: transport, onPaired: () {}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('扫码'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    camera.events.add(
      const BarcodeCapture(
        barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: 'valid')],
      ),
    );
    await tester.pump();
    expect(transport.received?.id, '11:22:33:44:55:66');
    expect(transport.received?.confirmationCode, '012345');
    expect(find.byType(TextField), findsNothing);
    transport.binding.complete();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'OHOS scan results use the shared binding and search fallback',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(
        () => messenger.setMockMethodCallHandler(ohosCapabilities, null),
      );
      var nextScan = 0;
      messenger.setMockMethodCallHandler(ohosCapabilities, (call) async {
        expect(call.method, 'scanQrCode');
        return switch (nextScan++) {
          0 => 'not-a-pairing-code',
          1 => null,
          2 => throw PlatformException(code: 'unavailable'),
          _ => DemoFrame.pairingCode,
        };
      });
      final transport = _Transport();
      var paired = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: DevicePairingPage(
            transport: transport,
            onPaired: () => paired++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('扫码'));
      await tester.pumpAndSettle();
      for (final message in ['未识别为相框配对码，请重试。', '已取消扫码。', '系统扫码不可用，请使用蓝牙搜索。']) {
        await tester.tap(find.text('打开系统扫码'));
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        expect(transport.attempts, 0);
      }
      await tester.tap(find.text('蓝牙搜索'));
      await tester.pumpAndSettle();
      expect(find.text(DemoFrame.demoName), findsNothing);
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      expect(find.text(DemoFrame.demoName), findsOneWidget);
      await tester.tap(find.text('扫码'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开系统扫码'));
      await tester.pump();
      expect(transport.attempts, 1);
      transport.binding.complete();
      await tester.pump();
      expect(paired, 1);
      expect(camera.starts, 0);
    },
    variant: const TargetPlatformVariant({TargetPlatform.ohos}),
  );

  testWidgets(
    'first launch waits for the OHOS scanner before allowing skip',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final scan = Completer<String?>();
      messenger.setMockMethodCallHandler(ohosCapabilities, (_) => scan.future);
      addTearDown(
        () => messenger.setMockMethodCallHandler(ohosCapabilities, null),
      );
      final transport = _Transport();
      var skipped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: OnboardingFlow(
            step: OnboardingStep.pairing,
            transport: transport,
            onAccept: (_) async {},
            onPaired: () {},
            onSkip: () => skipped = true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('扫码'));
      await tester.pumpAndSettle();
      final scanner = find.text('打开系统扫码');
      await tester.ensureVisible(scanner);
      await tester.tap(scanner);
      await tester.pump();

      final skip = find.widgetWithText(TextButton, '稍后配对');
      expect(tester.widget<TextButton>(skip).onPressed, isNull);
      scan.complete(null);
      await tester.pumpAndSettle();
      expect(find.text('已取消扫码。'), findsOneWidget);
      await tester.tap(skip);
      expect(skipped, isTrue);
      expect(transport.attempts, 0);
    },
    variant: const TargetPlatformVariant({TargetPlatform.ohos}),
  );

  testWidgets(
    'OHOS QR address failure switches to nearby search and asks for a fresh code',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        ohosCapabilities,
        (_) async => DemoFrame.pairingCode,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(ohosCapabilities, null),
      );
      final transport = _OhosFallbackTransport()..binding.complete();
      var paired = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: DevicePairingPage(
            transport: transport,
            onPaired: () => paired++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('扫码'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开系统扫码'));
      await tester.pumpAndSettle();

      expect(
        find.text(FramePairingFailure.qrAddressUnavailable.message),
        findsOneWidget,
      );
      expect(find.text('附近设备'), findsOneWidget);
      expect(find.text('ChirpCanvas-AAAA'), findsNothing);
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      expect(find.text('若无法区分附近相框，请只保留目标相框通电并靠近，再重新搜索。'), findsOneWidget);
      expect(paired, 0);
      final target = find.text('ChirpCanvas-AAAA').first;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(find.byType(TextField), '654321');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(transport.received?.id, 'target');
      expect(transport.received?.confirmationCode, '654321');
      expect(paired, 1);
    },
    variant: const TargetPlatformVariant({TargetPlatform.ohos}),
  );

  testWidgets(
    'OHOS pairing also pairs via BLE scan with six-digit code',
    (tester) async {
      final transport = _ScannedCodeTransport();
      var paired = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: DevicePairingPage(
            transport: transport,
            onPaired: () => paired++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(canScanFrameQr, isTrue);
      expect(find.text('扫码'), findsOneWidget);
      expect(transport.searches, 0);
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      expect(transport.searches, 1);
      expect(find.text(DemoFrame.demoName), findsOneWidget);

      await tester.tap(find.text(DemoFrame.demoName));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final field = find.byType(TextField);
      expect(field, findsOneWidget);
      await tester.enterText(field, '012345');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(transport.attempts, 1);
      expect(transport.received?.confirmationCode, '012345');

      transport.binding.complete();
      await tester.pump();
      expect(paired, 1);
      expect(camera.starts, 0);
    },
    variant: const TargetPlatformVariant({TargetPlatform.ohos}),
  );

  testWidgets('onboarding skip and settings use the same injected controller', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'accepted_privacy_policy_version': privacyPolicyVersion,
    });
    final preferences = await SharedPreferences.getInstance();
    final frame = _InjectedFrame()..preview(paired: false);
    var created = 0;
    await tester.pumpWidget(
      ChirpCanvasApp(
        preferences: preferences,
        createFrame: ({required initiallyPaired, required savedLocation}) {
          created++;
          expect(initiallyPaired, isFalse);
          return frame;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(frame.transport.searches, 0);
    expect(frame.transport.attempts, 0);
    await tester.tap(find.text('稍后配对'));
    await tester.pumpAndSettle();
    expect(frame.isConnected, isFalse);

    await tester.tap(find.widgetWithText(TextButton, '配对相框'));
    await tester.pumpAndSettle();
    expect(frame.transport.searches, 0);
    await tester.tap(find.text('搜索附近相框'));
    await tester.pumpAndSettle();
    expect(frame.transport.searches, 1);
    await tester.tap(find.text(DemoFrame.demoName));
    await tester.pump();
    expect(frame.transport.attempts, 1);
    expect(
      await Navigator.of(
        tester.element(find.byType(DevicePairingPage)),
      ).maybePop(),
      isTrue,
    );
    expect(find.byType(DevicePairingPage), findsOneWidget);
    frame.transport.binding.complete();
    await tester.pumpAndSettle();
    expect(find.byType(DevicePairingPage), findsNothing);
    expect(frame.isConnected, isTrue);
    expect(frame.reconnects, 0);
    expect(created, 1);
    expect(preferences.getBool('first_launch_device_paired'), isTrue);

    frame.disconnect();
    await tester.pump();
    final reconnect = find.widgetWithText(TextButton, '重新连接');
    final connect = tester.widget<TextButton>(reconnect).onPressed!;
    connect();
    connect();
    await tester.pump();
    expect(frame.reconnects, 1);
    expect(tester.widget<TextButton>(reconnect).onPressed, isNull);
    frame.allowReconnect.complete();
    await tester.pumpAndSettle();
    expect(frame.isConnected, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
