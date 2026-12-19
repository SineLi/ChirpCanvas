import 'package:chirpcanvas/harmony_privacy_gate.dart';
import 'package:chirpcanvas/harmony_review_recording.dart' as recording;
import 'package:chirpcanvas/ohos_ble_transport.dart';
import 'package:chirpcanvas/ohos_capabilities.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'recording requests consent once and gates the demo until agreed',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var agreed = false;
      var requests = 0;
      var locationRequests = 0;
      late MockStreamHandlerEventSink events;
      messenger.setMockStreamHandler(
        ohosPrivacyEvents,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            events = sink;
          },
        ),
      );
      messenger.setMockMethodCallHandler(ohosCapabilities, (call) async {
        if (call.method == 'requestHostedPrivacyConsent') {
          requests++;
          return null;
        }
        if (call.method == 'isHostedPrivacyAgreed') return agreed;
        if (call.method == 'readCurrentLocation') {
          locationRequests++;
          return {'latitude': 22.32, 'longitude': 114.17};
        }
        throw MissingPluginException();
      });

      final bluetoothCalls = <String>[];
      messenger.setMockMethodCallHandler(ohosBleMethods, (call) async {
        bluetoothCalls.add(call.method);
        if (bluetoothCalls.length == 1) {
          throw PlatformException(code: 'permissionDenied');
        }
        return null;
      });
      await recording.main();
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.text('只读模式'), findsOneWidget);
      events.success(null);
      await tester.pumpAndSettle();
      expect(requests, 1);

      agreed = true;
      events.success(null);
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(find.text('窗边相框'), findsNothing);
      await tester.ensureVisible(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      expect(bluetoothCalls, isEmpty);
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      expect(bluetoothCalls, ['requestBluetoothPermission']);
      expect(find.text('请允许蓝牙权限后重试。'), findsOneWidget);
      expect(find.text('窗边相框'), findsNothing);
      expect(find.text('稍后配对'), findsOneWidget);
      await tester.ensureVisible(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      expect(find.text('窗边相框'), findsOneWidget);
      expect(bluetoothCalls, List.filled(2, 'requestBluetoothPermission'));
      await tester.ensureVisible(find.text('窗边相框'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('窗边相框'));
      await tester.pumpAndSettle();
      expect(find.text('设置相框位置'), findsWidgets);
      expect(bluetoothCalls, List.filled(3, 'requestBluetoothPermission'));
      expect(locationRequests, 0);
      await tester.ensureVisible(find.text('使用当前位置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('使用当前位置'));
      await tester.pumpAndSettle();
      expect(locationRequests, 1);
      expect(find.text('完成'), findsOneWidget);
      expect(find.text('尚未设置位置'), findsNothing);
      expect(requests, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.ohos}),
  );

  testWidgets(
    'Harmony skips full startup until the privacy service confirms consent',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var agreed = false;
      var loads = 0;
      late MockStreamHandlerEventSink privacyEvents;
      messenger.setMockStreamHandler(
        ohosPrivacyEvents,
        MockStreamHandler.inline(
          onListen: (_, events) {
            privacyEvents = events;
          },
        ),
      );
      messenger.setMockMethodCallHandler(ohosCapabilities, (call) async {
        expect(call.method, 'isHostedPrivacyAgreed');
        return agreed;
      });

      await tester.pumpWidget(
        HarmonyPrivacyGate(
          loadApp: () async {
            loads++;
            return const MaterialApp(home: Scaffold(body: Text('完整功能')));
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('只读模式'), findsOneWidget);
      expect(find.text('关于 ChirpCanvas'), findsOneWidget);
      expect(loads, 0);

      // A broadcast alone cannot unlock device features.
      privacyEvents.success(null);
      await tester.pumpAndSettle();
      expect(loads, 0);

      agreed = true;
      privacyEvents.success(null);
      await tester.pumpAndSettle();
      expect(find.text('完整功能'), findsOneWidget);
      expect(loads, 1);

      agreed = false;
      privacyEvents.success(null);
      await tester.pumpAndSettle();
      expect(find.text('只读模式'), findsOneWidget);
      expect(find.text('完整功能'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Harmony retries consent through the system dialog from read-only',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var consentRequested = false;
      messenger.setMockStreamHandler(
        ohosPrivacyEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(ohosCapabilities, (call) async {
        if (call.method == 'requestHostedPrivacyConsent') {
          consentRequested = true;
          return null;
        }
        expect(call.method, 'isHostedPrivacyAgreed');
        if (!consentRequested) throw PlatformException(code: 'unavailable');
        return true;
      });

      await tester.pumpWidget(
        HarmonyPrivacyGate(
          loadApp: () async =>
              const MaterialApp(home: Scaffold(body: Text('完整功能'))),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂时无法确认隐私签署状态。'), findsOneWidget);
      await tester.tap(find.text('查看并选择隐私设置'));
      await tester.pumpAndSettle();
      expect(consentRequested, isTrue);
      expect(find.text('完整功能'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
