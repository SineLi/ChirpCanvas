import 'package:chirpcanvas/bird_catalog.dart';
import 'package:chirpcanvas/detection.dart';
import 'package:chirpcanvas/detection_distribution.dart';
import 'package:chirpcanvas/detection_list.dart';
import 'package:chirpcanvas/network_access.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final time = DateTime(2026, 11, 29, 9);

  test('catalog identity and recognition snapshot survive decoded rows', () {
    expect(deploymentSpecies.length, 256);
    expect(
      deploymentSpecies.map((bird) => bird.deploymentIndex),
      List<int>.generate(256, (index) => index),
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

  testWidgets('dense scatter stays selectable and has a species legend', (
    tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetectionDistribution(
            todayEntries: [
              for (final bird in deploymentSpecies)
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
    await tester.tap(find.byTooltip('鸟种颜色图例'));
    await tester.pumpAndSettle();
    expect(find.text('苍鹰'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('records build lazily and missing images open offline', (
    tester,
  ) async {
    final events = [
      for (final bird in deploymentSpecies)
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
    expect(find.byIcon(Icons.flutter_dash_rounded), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
