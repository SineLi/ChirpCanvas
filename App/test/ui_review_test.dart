import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/privacy_policy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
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
    expect(find.textContaining('/ 256 种'), findsOneWidget);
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
    expect(find.textContaining('/ 256 种'), findsOneWidget);
    final search = tester.widget<SearchBar>(find.byType(SearchBar));
    expect(search.controller?.text, 'PYCNONOTUS');
    expect(search.focusNode?.hasFocus, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
