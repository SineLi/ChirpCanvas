import 'dart:typed_data';

import 'package:chirpcanvas/bird_catalog.dart';
import 'package:chirpcanvas/ble_frame.dart';
import 'package:chirpcanvas/ble_link.dart';
import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/detection.dart';
import 'package:chirpcanvas/frame_controller.dart';
import 'package:chirpcanvas/frame_dates.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/privacy_policy.dart';
import 'package:chirpcanvas/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final withNavigation in [false, true]) {
    testWidgets(
      'feedback uses default placement with navigation: $withNavigation',
      (tester) async {
        late BuildContext bodyContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  bodyContext = context;
                  return const SizedBox.expand();
                },
              ),
              bottomNavigationBar: withNavigation
                  ? NavigationBar(
                      destinations: const [
                        NavigationDestination(
                          icon: Icon(Icons.home),
                          label: '首页',
                        ),
                        NavigationDestination(
                          icon: Icon(Icons.settings),
                          label: '设置',
                        ),
                      ],
                    )
                  : null,
            ),
          ),
        );
        showFeedback(bodyContext, '上一条提示');
        await tester.pumpAndSettle();
        showFeedback(bodyContext, '最新提示');
        await tester.pumpAndSettle();
        final snack = find.byType(SnackBar);
        expect(find.text('上一条提示'), findsNothing);
        expect(find.text('最新提示'), findsOneWidget);
        expect(tester.widget<SnackBar>(snack).behavior, isNull);
        expect(
          tester.getSize(snack).width,
          tester.getSize(find.byType(Scaffold)).width,
        );
        final lowerEdge = withNavigation
            ? find.byType(NavigationBar)
            : find.byType(Scaffold);
        final bottom = withNavigation
            ? tester.getTopLeft(lowerEdge).dy
            : tester.getBottomLeft(lowerEdge).dy;
        expect(tester.getBottomLeft(snack).dy, moreOrLessEquals(bottom));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('settings can cancel or confirm clearing history offline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final frame = DemoFrame()
      ..disconnect()
      ..log = DetectionLog([
        Detection(eventSeq: 1, bird: deploymentSpecies.first, time: localToday),
      ]);
    SharedPreferences.setMockInitialValues({
      'accepted_privacy_policy_version': privacyPolicyVersion,
      'first_launch_device_paired': true,
    });
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ChirpCanvasApp(
        preferences: preferences,
        createFrame: ({required initiallyPaired, required savedLocation}) =>
            frame,
      ),
    );
    await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
    await tester.pumpAndSettle();
    final entry = find.text('清除本地识别记录');
    await tester.scrollUntilVisible(
      entry.hitTestable(),
      180,
      scrollable: find.descendant(
        of: find.byKey(const PageStorageKey('frame')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(frame.log.firstBySpecies, isNotEmpty);

    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除记录'));
    await tester.pumpAndSettle();
    expect(frame.log.firstBySpecies, isEmpty);
    expect(frame.connection, FrameConnection.disconnected);
    expect(find.text('已清除本地识别记录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('history can select a cached day after a clock rollback', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final today = localToday;
    final cachedDay = DateUtils.addDaysToDate(today, 2);
    final frame = DemoFrame()
      ..log = DetectionLog([
        Detection(eventSeq: 1, bird: deploymentSpecies.first, time: cachedDay),
      ]);
    SharedPreferences.setMockInitialValues({
      'accepted_privacy_policy_version': privacyPolicyVersion,
      'first_launch_device_paired': true,
    });
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ChirpCanvasApp(
        preferences: preferences,
        createFrame: ({required initiallyPaired, required savedLocation}) =>
            frame,
      ),
    );
    await tester.tap(find.widgetWithText(NavigationDestination, '识别记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, '自选日期'));
    await tester.pumpAndSettle();
    final picker = tester.widget<DateRangePickerDialog>(
      find.byType(DateRangePickerDialog),
    );
    expect(picker.initialDateRange!.end, today);
    expect(picker.lastDate, cachedDay);
    Navigator.of(
      tester.element(find.byType(DateRangePickerDialog)),
    ).pop(DateTimeRange(start: cachedDay, end: cachedDay));
    await tester.pumpAndSettle();
    expect(find.text(deploymentSpecies.first.label), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('daily recognition coverage handles midnight and mode changes', () {
    final frame = DemoFrame();
    addTearDown(frame.dispose);
    frame.setRecognitionSchedule(const [
      RecognitionWindow(
        TimeOfDay(hour: 22, minute: 0),
        TimeOfDay(hour: 6, minute: 0),
      ),
      RecognitionWindow(
        TimeOfDay(hour: 12, minute: 0),
        TimeOfDay(hour: 13, minute: 0),
      ),
    ]);
    expect(frame.recognitionCoverage.toList(), [
      (start: 360, end: 720),
      (start: 780, end: 1320),
    ]);
    frame.setRecognitionScheduleMode(RecognitionScheduleMode.recognizeWithin);
    expect(frame.recognitionCoverage.toList(), [
      (start: 0, end: 360),
      (start: 720, end: 780),
      (start: 1320, end: 1440),
    ]);
    frame.setRecognitionSchedule([]);
    expect(frame.recognitionCoverage, isEmpty);
    expect(
      const RecognitionWindow(
        TimeOfDay(hour: 8, minute: 0),
        TimeOfDay(hour: 18, minute: 0),
      ),
      RecognitionWindow(
        TimeOfDay(hour: 8, minute: 0),
        TimeOfDay(hour: 18, minute: 0),
      ),
    );
    expect(
      [
        const RecognitionWindow(
          TimeOfDay(hour: 8, minute: 0),
          TimeOfDay(hour: 18, minute: 0),
        ),
      ].indexOf(
        RecognitionWindow(
          TimeOfDay(hour: 8, minute: 0),
          TimeOfDay(hour: 18, minute: 0),
        ),
      ),
      0,
    );
  });

  testWidgets('retains history tab and search, persists dark mode', (
    tester,
  ) async {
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
    await tester.tap(find.widgetWithText(NavigationDestination, '识别记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, '我的鸟种'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已发现 '), findsOneWidget);
    expect(find.textContaining('/ 256'), findsNothing);
    await tester.tap(find.byTooltip('搜索我的鸟种'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchBar), 'PYCNONOTUS');
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
    await tester.pumpAndSettle();
    final dark = find.widgetWithText(SwitchListTile, '暗色模式');
    await tester.ensureVisible(dark);
    await tester.pumpAndSettle();
    await tester.tap(dark);
    await tester.pumpAndSettle();
    expect(preferences.getBool('dark_mode'), isTrue);
    await tester.tap(find.widgetWithText(NavigationDestination, '识别记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已发现 '), findsOneWidget);
    expect(find.textContaining('/ 256'), findsNothing);
    final search = tester.widget<SearchBar>(find.byType(SearchBar));
    expect(search.controller?.text, 'PYCNONOTUS');
    expect(search.focusNode?.hasFocus, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'ordinary disconnect stays quiet and an invalid pairing can be retried',
    (tester) async {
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

      expect(find.byTooltip('切换演示状态'), findsNothing);
      expect(find.byIcon(Icons.science_outlined), findsNothing);

      Future<void> preview(String label) async {
        await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
        await tester.pumpAndSettle();
        final aboutTile = find.text('关于 ChirpCanvas');
        await tester.ensureVisible(aboutTile);
        await tester.pumpAndSettle();
        await tester.tap(aboutTile);
        await tester.pumpAndSettle();
        expect(find.text('版本 0.1.0'), findsOneWidget);
        expect(find.textContaining('原型'), findsNothing);
        await tester.longPress(find.text('版本 0.1.0'));
        await tester.pumpAndSettle();
        expect(find.text('测试功能'), findsOneWidget);
        expect(find.text('预览相框告警'), findsNothing);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手动同步'));
      await tester.pump();
      expect(find.text('同步中'), findsWidgets);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.pumpAndSettle(const Duration(milliseconds: 500));

      await preview('预览未连接状态');
      expect(find.text('未连接'), findsWidgets);
      expect(find.widgetWithText(TextButton, '重新连接'), findsOneWidget);
      expect(find.text('手动同步'), findsNothing);
      expect(find.text('换绑与恢复出厂'), findsNothing);
      expect(find.textContaining('校时'), findsNothing);
      expect(find.textContaining('请确认相框已通电'), findsNothing);

      await tester.tap(find.widgetWithText(NavigationDestination, '首页'));
      await tester.pumpAndSettle();
      expect(find.text('未连接'), findsWidgets);
      expect(find.text('未收到相框信号'), findsNothing);

      await preview('预览连接异常');
      expect(find.text('连接异常'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '重新配对'), findsOneWidget);
      expect(find.text('手动同步'), findsNothing);

      await preview('预览未配对状态');
      expect(find.widgetWithText(TextButton, '配对相框'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'about debug menu pairs a virtual frame from real BLE mode and can restore real BLE',
    (tester) async {
      tester.view.physicalSize = const Size(390, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'accepted_privacy_policy_version': privacyPolicyVersion,
        'first_launch_device_paired': false,
      });
      final preferences = await SharedPreferences.getInstance();
      var realCreated = 0;
      await tester.pumpWidget(
        ChirpCanvasApp(
          preferences: preferences,
          createFrame: ({required initiallyPaired, required savedLocation}) {
            realCreated++;
            return BleFrame(
              transport: _IdleBleTransport(),
              historyStore: null,
              readPhoneLocation: null,
              savedLocation: savedLocation,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(realCreated, 1);
      expect(find.widgetWithText(TextButton, '配对相框'), findsOneWidget);

      Future<void> openAboutMenu() async {
        await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
        await tester.pumpAndSettle();
        final aboutTile = find.text('关于 ChirpCanvas');
        await tester.ensureVisible(aboutTile);
        await tester.pumpAndSettle();
        await tester.tap(aboutTile);
        await tester.pumpAndSettle();
        await tester.longPress(find.text('版本 0.1.0'));
        await tester.pumpAndSettle();
        expect(find.text('测试功能'), findsOneWidget);
      }

      await openAboutMenu();
      expect(find.text('配对虚拟相框'), findsOneWidget);
      expect(find.text('恢复真实蓝牙模式'), findsNothing);
      await tester.tap(find.text('配对虚拟相框'));
      await tester.pumpAndSettle();
      expect(find.text(DemoFrame.demoName), findsNothing);
      await tester.tap(find.text('搜索附近相框'));
      await tester.pumpAndSettle();

      expect(find.text(DemoFrame.demoName), findsOneWidget);
      await tester.tap(find.text(DemoFrame.demoName));
      await tester.pumpAndSettle();

      expect(find.text('已连接'), findsWidgets);

      await openAboutMenu();
      expect(find.text('恢复真实蓝牙模式'), findsOneWidget);
      await tester.tap(find.text('恢复真实蓝牙模式'));
      await tester.pumpAndSettle();

      expect(realCreated, 2);
      expect(find.widgetWithText(TextButton, '配对相框'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}

class _IdleBleTransport extends BleGattTransport {
  @override
  Stream<BleLinkEvent> get events => const Stream.empty();

  @override
  Future<List<PairingCandidate>> scan() async => const [];

  @override
  Future<Uint8List> owner() async => Uint8List.fromList(List.filled(16, 1));

  @override
  Future<String?> boundAddress() async => null;

  @override
  Future<void> rememberAddress(String address) async {}

  @override
  Future<int> connect(
    String address, {
    bool allowDeviceChooser = false,
  }) async => throw FramePairingFailure.noRadioDevices;

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> write(Uint8List bytes) async {}
}
