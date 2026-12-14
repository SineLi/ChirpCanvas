import 'package:chirpcanvas/harmony_privacy_gate.dart';
import 'package:chirpcanvas/ohos_capabilities.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
