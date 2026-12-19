import 'dart:async';

import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/frame_controller.dart';
import 'package:chirpcanvas/frame_location.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/ohos_capabilities.dart';
import 'package:chirpcanvas/onboarding_page.dart';
import 'package:chirpcanvas/privacy_policy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedLocationFrame extends DemoFrame {
  _DelayedLocationFrame()
    : super(readPhoneLocation: () async => FrameLocation.defaultDemoLocation);

  final ack = Completer<void>();
  int writes = 0;

  @override
  Future<void> setLocation(FrameLocation? value) async {
    writes++;
    await ack.future;
    super.setLocation(value);
  }
}

void main() {
  test(
    'connection auto-syncs the clock and distinguishes loss from rejection',
    () {
      final frame = DemoFrame()..preview(paired: false);
      addTearDown(frame.dispose);
      expect(frame.lastTimeSyncedAt, isNull);
      frame.connect();
      expect(frame.lastTimeSyncedAt, isNotNull);
      frame.disconnect();
      expect(frame.connection, FrameConnection.disconnected);
      frame.disconnect(pairingRejected: true);
      expect(frame.connection, FrameConnection.pairingError);
    },
  );

  test(
    'china provinces catalog has 34 provinces with unique ids and valid coords',
    () {
      expect(chinaProvinces.length, 34);
      final provinceIds = <String>{};
      final cityIds = <String>{};
      for (final province in chinaProvinces) {
        expect(provinceIds.add(province.id), isTrue, reason: province.id);
        expect(province.cities, isNotEmpty, reason: province.name);
        for (final city in province.cities) {
          expect(cityIds.add(city.id), isTrue, reason: city.id);
          expect(city.province, province.name);
          expect(city.latitude, inInclusiveRange(3.0, 54.0), reason: city.id);
          expect(
            city.longitude,
            inInclusiveRange(73.0, 136.0),
            reason: city.id,
          );
          expect(FrameLocation.forId(city.id), city);
        }
      }
      expect(FrameLocation.defaultDemoLocation.id, 'hong-kong');
      expect(FrameLocation.forId('non-existent'), isNull);
    },
  );

  testWidgets('first launch resumes position setup and saves a selected city', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(ChirpCanvasApp(preferences: preferences));
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(find.text(DemoFrame.demoName), findsNothing);
    await tester.ensureVisible(find.text('搜索附近相框'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索附近相框'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(DemoFrame.demoName));
    await tester.pumpAndSettle();
    await tester.tap(find.text(DemoFrame.demoName));
    await tester.pumpAndSettle();
    expect(find.byType(FrameLocationCard), findsOneWidget);
    expect(find.textContaining('计算日出日落时间'), findsOneWidget);
    expect(find.text('已自动校时'), findsNothing);
    expect(preferences.getBool('first_launch_location_pending'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(ChirpCanvasApp(preferences: preferences));
    await tester.pumpAndSettle();
    expect(find.byType(DevicePairingPage), findsNothing);
    expect(find.text('跳过位置'), findsOneWidget);
    final card = find.byType(FrameLocationCard);
    final unselectedHeight = tester.getSize(card).height;
    await tester.tap(find.text('手动选城市'));
    await tester.pumpAndSettle();
    expect(find.text('选择省份'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('广东省'),
      200,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('广东省'));
    await tester.pumpAndSettle();
    expect(find.text('选择地级市'), findsOneWidget);
    await tester.tap(find.byTooltip('返回选择省份'));
    await tester.pumpAndSettle();
    expect(find.text('选择省份'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('广东省'),
      200,
      scrollable: find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('广东省'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深圳市'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.getSize(card).height, unselectedHeight);
    expect(find.text('Asia/Shanghai'), findsNothing);
    expect(find.text('深圳市'), findsOneWidget);
    expect(find.text('清除位置').hitTestable(), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(preferences.getBool('first_launch_device_paired'), isTrue);
    expect(preferences.getBool('first_launch_location_pending'), isNull);
    expect(preferences.getString('frame_location_id'), 'shenzhen');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('municipality selection completes directly from province list', (
    tester,
  ) async {
    FrameLocation? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => FrameLocationCard(
              location: selected,
              onChanged: (value) => setState(() => selected = value),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('手动选城市'));
    await tester.pumpAndSettle();
    expect(find.text('选择省份'), findsOneWidget);
    await tester.tap(find.text('北京市'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(selected?.id, 'beijing');
    expect(find.text('北京市'), findsOneWidget);
  });

  testWidgets(
    'location setup waits for the device before allowing completion',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'accepted_privacy_policy_version': privacyPolicyVersion,
        'first_launch_location_pending': true,
      });
      final preferences = await SharedPreferences.getInstance();
      final frame = _DelayedLocationFrame();
      await tester.pumpWidget(
        ChirpCanvasApp(
          preferences: preferences,
          createFrame: ({required initiallyPaired, required savedLocation}) =>
              frame,
        ),
      );
      await tester.tap(find.text('使用当前位置'));
      await tester.pumpAndSettle();
      expect(frame.writes, 1);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '跳过位置'))
            .onPressed,
        isNull,
      );
      expect(preferences.getString('frame_location_id'), isNull);
      frame.ack.complete();
      await tester.pumpAndSettle();
      expect(preferences.getString('frame_location_id'), 'hong-kong');
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '完成'))
            .onPressed,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'welcome page opens privacy policy, and decline keeps user on welcome',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(ChirpCanvasApp(preferences: preferences));

      expect(find.text('仅用于加载鸟种参考照片；百科链接由外部浏览器打开'), findsNothing);
      expect(find.text('用户协议'), findsNothing);

      await tester.ensureVisible(find.text('隐私政策'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('隐私政策'));
      await tester.pumpAndSettle();
      expect(find.text('1. 我们如何收集和使用您的个人信息'), findsOneWidget);
      expect(find.text('5. 本地处理、音频与使用说明'), findsOneWidget);
      expect(find.text('开发者'), findsNothing);
      expect(find.text('联系邮箱'), findsNothing);
      expect(find.text('2026年12月6日'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      await tester.tap(find.text('暂不同意'));
      await tester.pumpAndSettle();
      expect(find.text('暂不使用 ChirpCanvas？'), findsOneWidget);
      expect(find.text('同意隐私政策后才能继续使用本应用。'), findsOneWidget);
      await tester.tap(find.text('返回阅读'));
      await tester.pumpAndSettle();
      expect(find.text('同意并继续'), findsOneWidget);
      expect(preferences.getInt('accepted_privacy_policy_version'), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  test(
    'privacy policy injects store publisher and contact email only when configured',
    () {
      final openSourceDoc = buildPrivacyPolicyDocument();
      expect(
        openSourceDoc.metadata.map((item) => item.label),
        equals(['更新与生效日期']),
      );
      expect(openSourceDoc.intro, startsWith('ChirpCanvas 是一款'));
      expect(
        openSourceDoc.sections.last.paragraphs.first,
        contains('公开代码仓库的反馈渠道'),
      );

      final storeDoc = buildPrivacyPolicyDocument(
        publisher: '示例开发者',
        contactEmail: 'privacy@example.com',
        policyDate: '2026年12月6日',
      );
      expect(
        storeDoc.metadata,
        equals([
          (label: '开发者', value: '示例开发者'),
          (label: '联系邮箱', value: 'privacy@example.com'),
          (label: '更新与生效日期', value: '2026年12月6日'),
        ]),
      );
      expect(storeDoc.intro, startsWith('ChirpCanvas 是由示例开发者（以下简称“我们”）为您提供的'));
      expect(
        storeDoc.sections.last.paragraphs,
        contains('邮箱：privacy@example.com\n我们将在收到您的反馈后 15 个工作日内回复处理。'),
      );
    },
  );

  testWidgets(
    'Harmony welcome continues to demo pairing and uses hosted policy',
    (tester) async {
      tester.view.physicalSize = const Size(390, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(ohosCapabilities, (call) async {
        calls.add(call.method);
        if (calls.length == 1) throw PlatformException(code: 'unavailable');
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(ohosCapabilities, null),
      );

      await tester.pumpWidget(ChirpCanvasApp(preferences: preferences));
      expect(find.text('隐私政策'), findsNothing);
      expect(find.text('暂不同意'), findsNothing);
      expect(find.text('同意并继续'), findsNothing);
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      expect(preferences.getInt('accepted_privacy_policy_version'), isNull);
      expect(preferences.getBool('first_launch_welcome_completed'), isTrue);
      expect(find.text(DemoFrame.demoName), findsNothing);
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(DemoFrame.demoName));
      await tester.tap(find.text(DemoFrame.demoName));
      await tester.pumpAndSettle();
      expect(find.text('设置相框位置'), findsWidgets);
      await tester.tap(find.text('跳过位置'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
      await tester.pumpAndSettle();
      final aboutTile = find.text('关于 ChirpCanvas');
      await tester.ensureVisible(aboutTile);
      await tester.pumpAndSettle();
      await tester.tap(aboutTile);
      await tester.pumpAndSettle();
      final policyTile = find.text('隐私政策');
      await tester.tap(policyTile);
      await tester.pumpAndSettle();
      expect(find.textContaining('暂时无法打开'), findsOneWidget);
      await tester.tap(policyTile);
      await tester.pumpAndSettle();
      expect(calls, ['openHostedPrivacyPolicy', 'openHostedPrivacyPolicy']);
      expect(find.byType(PrivacyPolicyPage), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: const TargetPlatformVariant({TargetPlatform.ohos}),
  );

  testWidgets('about page opens privacy policy', (tester) async {
    tester.view.physicalSize = const Size(390, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'accepted_privacy_policy_version': privacyPolicyVersion,
      'first_launch_device_paired': true,
    });
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(ChirpCanvasApp(preferences: preferences));

    await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
    await tester.pumpAndSettle();
    final aboutTile = find.text('关于 ChirpCanvas');
    await tester.ensureVisible(aboutTile);
    await tester.pumpAndSettle();
    await tester.tap(aboutTile);
    await tester.pumpAndSettle();

    expect(find.text('用户协议'), findsNothing);
    await tester.tap(find.text('隐私政策'));
    await tester.pumpAndSettle();
    expect(find.text('1. 我们如何收集和使用您的个人信息'), findsOneWidget);
    expect(find.text('6. 如何联系我们'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
