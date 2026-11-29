import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/frame_location.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/onboarding_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      expect(frame.connection, DemoConnection.disconnected);
      frame.disconnect(pairingRejected: true);
      expect(frame.connection, DemoConnection.pairingError);
    },
  );

  testWidgets('first launch resumes position setup and saves a selected city', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(ChirpCanvasApp(preferences: preferences));
    await tester.tap(find.text('同意隐私政策'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(DemoFrame.demoName));
    await tester.pumpAndSettle();
    expect(find.byType(FrameLocationCard), findsOneWidget);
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
    await tester.enterText(find.byType(SearchBar), 'TOKYO');
    await tester.pumpAndSettle();
    await tester.tap(find.text('东京'));
    await tester.pumpAndSettle();
    expect(tester.getSize(card).height, unselectedHeight);
    expect(find.text('Asia/Tokyo'), findsNothing);
    expect(find.text('清除位置').hitTestable(), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(preferences.getBool('first_launch_device_paired'), isTrue);
    expect(preferences.getBool('first_launch_location_pending'), isNull);
    expect(preferences.getString('frame_location_id'), 'tokyo');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
