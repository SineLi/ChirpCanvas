@TestOn('browser')
library;

import 'package:chirpcanvas/hit_log_protocol.dart';
import 'package:chirpcanvas/hit_log_store.dart';
import 'package:chirpcanvas/hit_log_sync.dart';
import 'package:chirpcanvas/local_hit_log_web.dart';
import 'package:chirpcanvas/simulated_hit_log.dart';
import 'package:flutter_test/flutter_test.dart';

const _device = 'test-frame';
final _generation = BigInt.parse('18364758544493064720');
const _first = (latestSequence: 2, nextBackfillSequence: 1);
const _second = (latestSequence: 3, nextBackfillSequence: 1);

void main() {
  late String databaseName;
  late HitLogStore store;

  setUp(() async {
    databaseName = 'chirp_test_${DateTime.now().microsecondsSinceEpoch}';
    store = await openBrowserHitLog(databaseName);
  });
  tearDown(() => store.close());

  test(
    'clearing history rejects a pending backfill from another tab',
    () async {
      final base = DateTime.utc(2026);
      for (final device in [_device, 'another-frame']) {
        await store.commitPage(
          deviceId: device,
          generation: _generation,
          blocks: [makeSimulatedBlock(sequence: 2, baseUtc: base, species: 42)],
          expectedCurrentGeneration: null,
          expectedCursor: null,
          cursor: _first,
        );
      }
      final secondTab = await openBrowserHitLog(databaseName);
      addTearDown(secondTab.close);
      await secondTab.clearLocalHistory();
      await expectLater(
        store.commitPage(
          deviceId: _device,
          generation: _generation,
          blocks: [makeSimulatedBlock(sequence: 1, baseUtc: base, species: 42)],
          expectedCurrentGeneration: _generation,
          expectedCursor: _first,
          cursor: (latestSequence: 2, nextBackfillSequence: 0),
        ),
        throwsStateError,
      );
      for (final device in [_device, 'another-frame']) {
        final cached = await store.readLog(device);
        expect(cached.generation, _generation);
        expect(cached.blocks, isEmpty);
        expect(await store.readCursor(device, _generation), (
          latestSequence: 2,
          nextBackfillSequence: 0,
        ));
      }
    },
  );

  test(
    'a failed page rolls back its first block and cursor across tabs',
    () async {
      final base = DateTime.utc(2026, 1, 1);
      final saved = makeSimulatedBlock(sequence: 2, baseUtc: base, species: 42);
      final extra = makeSimulatedBlock(sequence: 3, baseUtc: base, species: 42);
      final changed = makeSimulatedBlock(
        sequence: 2,
        baseUtc: base,
        species: 43,
      );
      await store.commitPage(
        deviceId: _device,
        generation: _generation,
        blocks: [saved],
        expectedCurrentGeneration: null,
        expectedCursor: null,
        cursor: _first,
      );
      final secondTab = await openBrowserHitLog(databaseName);
      addTearDown(secondTab.close);
      await expectLater(
        secondTab.commitPage(
          deviceId: _device,
          generation: _generation,
          blocks: [extra, changed],
          expectedCurrentGeneration: _generation,
          expectedCursor: _first,
          cursor: _second,
        ),
        throwsFormatException,
      );
      expect(await store.readCursor(_device, _generation), _first);
      expect(
        (await store.readLog(_device)).blocks.single.block.bytes,
        saved.bytes,
      );

      await store.commitPage(
        deviceId: _device,
        generation: _generation,
        blocks: [saved, extra],
        expectedCurrentGeneration: _generation,
        expectedCursor: _first,
        cursor: _second,
      );
      await expectLater(
        secondTab.commitPage(
          deviceId: _device,
          generation: _generation,
          blocks: [saved],
          expectedCurrentGeneration: _generation,
          expectedCursor: _first,
          cursor: _first,
        ),
        throwsStateError,
      );
      expect(await secondTab.readCursor(_device, _generation), _second);
      expect((await secondTab.readLog(_device)).generation, _generation);

      final newGeneration = _generation + BigInt.one;
      await secondTab.commitPage(
        deviceId: _device,
        generation: newGeneration,
        blocks: const [],
        expectedCurrentGeneration: _generation,
        expectedCursor: null,
        cursor: (latestSequence: 0, nextBackfillSequence: 0),
      );
      await expectLater(
        store.commitPage(
          deviceId: _device,
          generation: _generation,
          blocks: [saved],
          expectedCurrentGeneration: _generation,
          expectedCursor: _second,
          cursor: _second,
        ),
        throwsStateError,
      );
      final afterReset = await store.readLog(_device);
      expect(afterReset.generation, newGeneration);
      expect(afterReset.blocks.map((row) => row.generation).toSet(), {
        _generation,
      });
    },
  );

  test(
    'a disconnected V2 sync reopens offline and resumes both cursors',
    () async {
      final now = DateTime.utc(2026, 12, 2, 12);
      final fixture = simulatedRecentBlocks(now);
      final frame = SimulatedHitLog(
        generation: _generation,
        blocks: fixture.sublist(0, 3),
        maxBlocksPerPage: 1,
      );
      HitLogSynchronizer synchronizer() => HitLogSynchronizer(
        deviceId: _device,
        client: HitLogProtocolClient(frame.exchange),
        store: store,
      );
      await expectLater(
        synchronizer().sync(
          onPageCommitted: (_) async => frame.connected = false,
        ),
        throwsA(isA<SimulatedHitLogLinkLost>()),
      );
      expect(
        (await store.readLog(_device)).blocks.single.block.sequence,
        fixture[2].sequence,
      );
      await store.close();
      store = await openBrowserHitLog(databaseName);
      expect(await store.readCursor(_device, _generation), (
        latestSequence: fixture[2].sequence,
        nextBackfillSequence: fixture[1].sequence,
      ));
      frame
        ..connected = true
        ..blocks = fixture.sublist(0, 4);
      await synchronizer().sync(onPageCommitted: (_) async {});
      expect(
        (await store.readLog(_device)).blocks.map((row) => row.block.sequence),
        fixture.take(4).map((block) => block.sequence),
      );
    },
  );
}
