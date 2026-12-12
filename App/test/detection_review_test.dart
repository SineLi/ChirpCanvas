import 'dart:ui' as ui;

import 'package:chirpcanvas/bird_catalog.dart';
import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/frame_dates.dart';
import 'package:chirpcanvas/detection.dart';
import 'package:chirpcanvas/detection_distribution.dart';
import 'package:chirpcanvas/detection_list.dart';
import 'package:chirpcanvas/home_page.dart';
import 'package:chirpcanvas/network_access.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final time = DateTime(2026, 11, 29, 9);

  test('catalog identity and recognition snapshot survive decoded rows', () {
    expect(deploymentSpecies.length, 256);
    expect(
      deploymentSpecies.map((bird) => bird.deploymentIndex),
      List<int>.generate(256, (index) => index == 191 ? 205 : index),
    );
    expect(deploymentSpecies[14].scientificName, 'Alcedo atthis');
    final a = Detection(eventSeq: 1, bird: deploymentSpecies[0], time: time);
    final b = Detection(
      eventSeq: 1,
      bird: const BirdSpecies(0, '苍鹰', 'Astur gentilis', 'Eurasian Goshawk'),
      time: time,
    );
    final c = Detection(eventSeq: 2, bird: a.bird, time: time);
    expect(a, b);
    expect(a, isNot(c));
    final log = DetectionLog([a, c]);
    expect(log.forDay(time), [c, a]);
    expect(log.firstBySpecies[b.bird], a);
  });

  testWidgets('dense scatter stays selectable without a separate legend', (
    tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetectionDistribution(
            todayEntries: [
              for (final bird in deploymentSpecies.toSet())
                Detection(
                  eventSeq: bird.deploymentIndex,
                  bird: bird,
                  time: time,
                ),
            ],
            now: time,
            selectedHour: null,
            onHourSelected: (hour) => selected = hour,
          ),
        ),
      ),
    );
    final semantics = tester.ensureSemantics();

    await tester.tap(find.bySemanticsLabel('08:00–10:00 识别记录'));
    expect(selected, 8);
    semantics.dispose();
    expect(find.byTooltip('鸟种颜色图例'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test(
    'all deployment birds have a distinct, decodable bundled portrait',
    () async {
      final birds = deploymentSpecies.toSet();
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final paths = manifest
          .listAssets()
          .where((path) => path.startsWith('assets/birds/'))
          .toSet();
      for (final bird in birds) {
        final portrait = bird.portrait!;
        expect(
          paths.remove(portrait.asset),
          isTrue,
          reason: bird.scientificName,
        );
        final bytes = await rootBundle.load(portrait.asset);
        final codec = await ui.instantiateImageCodec(
          bytes.buffer.asUint8List(),
        );
        final frame = await codec.getNextFrame();
        expect(frame.image.width / frame.image.height, portrait.aspectRatio);
        frame.image.dispose();
        codec.dispose();
      }
    },
  );

  test('the active catalog maps six changed slots to five presentations', () {
    final replacements = {
      52: ('Pica serica', 10868),
      54: ('Aegithalos concinnus', 7488),
      186: ('Copsychus saularis', 8835),
      191: ('Suthora webbiana', 8182),
      205: ('Suthora webbiana', 8182),
      221: ('Yungipicus canicapillus', 3776),
    };
    expect(deploymentSpecies.toSet(), hasLength(255));
    for (final MapEntry(key: index, value: (name, encyclopediaId))
        in replacements.entries) {
      final bird = deploymentSpecies[index];
      expect(bird.scientificName, name);
      expect(bird.encyclopediaUri.pathSegments[1], '$encyclopediaId');
      expect(
        bird.photos.single.licenseUrl,
        startsWith('https://creativecommons.org/'),
      );
    }
    expect(deploymentSpecies[191], same(deploymentSpecies[205]));
  });

  testWidgets(
    'records build lazily and the full bird illustration opens offline',
    (tester) async {
      final events = [
        for (final bird in deploymentSpecies.toSet())
          Detection(eventSeq: bird.deploymentIndex, bird: bird, time: time),
      ];
      await tester.pumpWidget(
        AppNetworkAccess(
          allowed: false,
          onChanged: null,
          saveFailed: false,
          child: MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  DetectionList(entries: events, log: DetectionLog(events)),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ListTile).evaluate().length, lessThan(30));
      await tester.tap(find.text('苍鹰'));
      await tester.pumpAndSettle();
      expect(find.text('查看鸟种百科'), findsOneWidget);
      final illustration = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is AssetImage &&
              (widget.image as AssetImage).assetName ==
                  deploymentSpecies.first.portrait!.asset,
        ),
      );
      expect(illustration, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('single detection list card renders without errors', (
    tester,
  ) async {
    final single = [
      Detection(eventSeq: 1, bird: deploymentSpecies[0], time: time),
    ];
    await tester.pumpWidget(
      AppNetworkAccess(
        allowed: false,
        onChanged: null,
        saveFailed: false,
        child: MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                DetectionList(entries: single, log: DetectionLog(single)),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.byType(ListTile), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('today and hourly views exclude entries with invalid time', (
    tester,
  ) async {
    final now = DateTime.now();
    final sameBandDay = DateTime(now.year, now.month, now.day, 9, 15);
    final band = hourBandStart(9);
    final frame = DemoFrame()
      ..log = DetectionLog([
        Detection(
          eventSeq: 1,
          bird: deploymentSpecies[0],
          time: sameBandDay,
          timeValid: false,
        ),
        Detection(
          eventSeq: 2,
          bird: deploymentSpecies[14],
          time: sameBandDay.add(const Duration(minutes: 5)),
        ),
      ]);
    addTearDown(frame.dispose);
    await tester.pumpWidget(
      AppNetworkAccess(
        allowed: false,
        onChanged: null,
        saveFailed: false,
        child: MaterialApp(
          home: Scaffold(
            body: HomePage(
              frame: frame,
              openHistory: () {},
              openSettings: () {},
            ),
          ),
        ),
      ),
    );
    expect(find.text('时间未确认'), findsNothing);
    final semantics = tester.ensureSemantics();
    await tester.tap(find.bySemanticsLabel('${formatHourRange(band)} 识别记录'));
    await tester.pumpAndSettle();
    semantics.dispose();
    expect(find.text('普通翠鸟'), findsOneWidget);
    expect(find.text('苍鹰'), findsNothing);
    expect(find.text('时间未确认'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('all deployment species have licensed online reference photos', () {
    for (final bird in deploymentSpecies.toSet()) {
      expect(bird.photos, isNotEmpty, reason: bird.scientificName);
      for (final photo in bird.photos) {
        expect(photo.author.trim(), isNotEmpty, reason: bird.scientificName);
        expect(photo.license.trim(), isNotEmpty, reason: bird.scientificName);
        expect(
          photo.licenseUrl,
          startsWith('https://'),
          reason: bird.scientificName,
        );
      }
    }
  });

  test('all deployment species have distinct dongniao encyclopedia pages', () {
    final ids = <String>{};
    final birds = deploymentSpecies.toSet();
    for (final bird in birds) {
      final uri = bird.encyclopediaUri;
      final segments = uri.pathSegments;
      expect(uri.host, 'dongniao.net', reason: bird.scientificName);
      expect(segments, hasLength(5), reason: bird.scientificName);
      expect(segments.first, 'nd', reason: bird.scientificName);
      expect(int.tryParse(segments[1]), isNotNull, reason: bird.scientificName);
      expect(ids.add(segments[1]), isTrue, reason: bird.scientificName);
    }
    expect(ids, hasLength(birds.length));
  });
}
