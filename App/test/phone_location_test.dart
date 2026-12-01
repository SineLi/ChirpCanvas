import 'dart:async';

import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/privacy_policy.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chirpcanvas/frame_location.dart';
import 'package:chirpcanvas/phone_location.dart';
import 'package:chirpcanvas/simulated_frame_device.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('chirpcanvas/phone_location');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  test(
    'a cleared Android position restores just the UTC offset after restart',
    () {
      const offset = Duration(hours: 8);
      final saved = encodeAndroidSavedPosition(null, offset);
      expect(saved, isNotNull);
      expect(FrameLocation.forId(saved), isNull);
      final device = SimulatedFrameDevice(
        initialUtcOffset: decodeAndroidSavedOffset(saved),
      );
      final session = device.bind('test-phone');
      final position = device.readPosition(session);
      expect(position.location, isNull);
      expect(position.utcOffset, offset);
      expect(decodeAndroidSavedOffset('offset:841'), isNull);
      expect(decodeAndroidSavedOffset('hong-kong'), isNull);
    },
  );

  test(
    'a previous Android location request still pending reports busy',
    () async {
      messenger.setMockMethodCallHandler(_channel, (_) async {
        throw PlatformException(code: 'busy');
      });
      await expectLater(
        readAndroidPhoneLocation(),
        throwsA(FrameLocationLookupFailure.busy),
      );
    },
  );

  test('phone location preferences preserve WGS84 and fixed offset', () {
    final location = FrameLocation.phone(
      22.35241,
      114.1254,
      const Duration(hours: 8),
    );
    final restored = FrameLocation.forId(location.id)!;
    expect(restored, location);
    expect(restored.city, '香港附近');
    expect(restored.latitude, 22.352);
    expect(restored.longitude, 114.125);
    expect(restored.utcOffset, const Duration(hours: 8));
    expect(FrameLocation.forId('phone:NaN,114,480'), isNull);
    expect(FrameLocation.forId('phone:181,114,480'), isNull);
  });

  test(
    'distant and ambiguous fixes retain their coordinates without a city guess',
    () {
      final london = FrameLocation.phone(51.5074, -0.1278, Duration.zero);
      expect(london.city, '手机当前位置');
      expect(london.coordinatesLabel, '北纬 51.507° · 西经 0.128°');

      final hongKong = FrameLocation.forId('hong-kong')!;
      final shenzhen = FrameLocation.forId('shenzhen')!;
      final between = FrameLocation.phone(
        (hongKong.latitude + shenzhen.latitude) / 2,
        (hongKong.longitude + shenzhen.longitude) / 2,
        const Duration(hours: 8),
      );
      expect(between.city, '手机当前位置');
      expect(hongKong.coordinatesLabel, '北纬 22.278° · 东经 114.175°');
      expect(
        FrameLocation.forId('sansha')!.coordinatesLabel,
        '北纬 16.831° · 东经 112.349°',
      );
    },
  );

  testWidgets(
    'manual city flow skips the phone permission and denied can retry',
    (tester) async {
      var requests = 0;
      messenger.setMockMethodCallHandler(_channel, (call) async {
        expect(call.method, 'readCurrentLocation');
        requests++;
        if (requests == 1) throw PlatformException(code: 'denied');
        return {'latitude': 22.35241, 'longitude': 114.1254};
      });
      FrameLocation? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => FrameLocationCard(
                location: selected,
                readPhoneLocation: readAndroidPhoneLocation,
                onChanged: (location) => setState(() => selected = location),
              ),
            ),
          ),
        ),
      );
      expect(requests, 0);
      await tester.tap(find.text('手动选城市'));
      await tester.pumpAndSettle();
      expect(find.text('北纬 39.907° · 东经 116.397°'), findsOneWidget);
      await tester.tap(find.text('北京市'));
      await tester.pumpAndSettle();
      expect(requests, 0);
      expect(selected?.id, 'beijing');
      await tester.tap(find.text('使用当前位置'));
      await tester.pumpAndSettle();
      expect(find.text('未获定位权限，可以手动选城市。'), findsOneWidget);
      expect(selected?.id, 'beijing');
      await tester.tap(find.text('使用当前位置'));
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(selected?.city, '香港附近');
      expect(find.text('香港附近'), findsOneWidget);
      expect(find.text('北纬 22.352° · 东经 114.125°'), findsOneWidget);
      expect(selected?.latitude, 22.352);
      expect(selected?.utcOffset, DateTime.now().timeZoneOffset);
    },
  );

  testWidgets('skipping setup discards a phone location that arrives later', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'accepted_privacy_policy_version': privacyPolicyVersion,
      'first_launch_location_pending': true,
      'frame_location_id': 'beijing',
    });
    final preferences = await SharedPreferences.getInstance();
    final phoneFix = Completer<FrameLocation>();
    final frame = DemoFrame(readPhoneLocation: () => phoneFix.future);
    final saved = <String?>[];
    await tester.pumpWidget(
      ChirpCanvasApp(
        preferences: preferences,
        createFrame: ({required initiallyPaired, required savedLocation}) {
          expect(savedLocation, isNull);
          return frame;
        },
        locationPreference: (savedId: '', save: (id) async => saved.add(id)),
      ),
    );
    await tester.tap(find.text('使用当前位置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('跳过位置'));
    // 在旧的位置页退出动画期间收到定位，也不能修改跳过后的设置。
    await tester.pump();
    phoneFix.complete(
      FrameLocation.phone(22.352, 114.125, const Duration(hours: 8)),
    );
    await tester.pumpAndSettle();
    expect(frame.location, isNull);
    expect(saved, isEmpty);
    expect(preferences.getString('frame_location_id'), 'beijing');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
