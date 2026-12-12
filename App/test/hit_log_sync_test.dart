import 'dart:io';
import 'dart:typed_data';

import 'package:chirpcanvas/bird_catalog.dart';
import 'package:chirpcanvas/hit_log_block.dart';
import 'package:chirpcanvas/hit_log_projection.dart';
import 'package:chirpcanvas/hit_log_protocol.dart';
import 'package:chirpcanvas/hit_log_store.dart';
import 'package:chirpcanvas/hit_log_sync.dart';
import 'package:chirpcanvas/simulated_hit_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _generation = BigInt.parse('18364758544493064720');
const _deviceId = 'frame-a';

HitLogBlock _block(int sequence, {int species = 42, DateTime? base}) =>
    makeSimulatedBlock(
      sequence: sequence,
      baseUtc: base ?? DateTime.utc(2026, 3, 1, 0, 0, sequence * 9),
      species: species,
    );

List<HitLogBlock> _range(int from, int to) => [
  for (var seq = from; seq <= to; seq++) _block(seq),
];

void main() {
  late Directory directory;
  late String databasePath;
  late HitLogStore store;
  late SimulatedHitLog frame;
  late List<HitLogPageRequest> requests;
  void Function(HitLogPageRequest)? beforePage;

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('chirp_hit_log_');
    databasePath = '${directory.path}${Platform.pathSeparator}log.db';
    store = await HitLogStore.open(databaseFactoryFfi, databasePath);
    frame = SimulatedHitLog(
      generation: _generation,
      blocks: _range(1, 6),
      maxBlocksPerPage: 1,
    );
    requests = [];
    beforePage = null;
  });
  tearDown(() async {
    await store.close();
    await databaseFactoryFfi.deleteDatabase(databasePath);
    await directory.delete();
  });

  HitLogSynchronizer newSync() => HitLogSynchronizer(
    deviceId: _deviceId,
    store: store,
    client: HitLogProtocolClient((encoded) {
      final message = HitLogWire.decodeMessage(encoded);
      if (message.type == HitLogMessageType.readPage) {
        final page = HitLogWire.decodePageRequest(message.body);
        requests.add(page);
        beforePage?.call(page);
      }
      return frame.exchange(encoded);
    }),
  );

  Future<void> ignorePage(BigInt _) async {}

  test('clearing all cached history only allows incremental sync', () async {
    final previous = _generation - BigInt.one;
    for (final (device, generation, sequence) in [
      (_deviceId, previous, 1),
      (_deviceId, _generation, 6),
      ('another-frame', _generation, 4),
    ]) {
      await store.commitPage(
        deviceId: device,
        generation: generation,
        blocks: [_block(sequence)],
        expectedCurrentGeneration: await store.readCurrentGeneration(device),
        expectedCursor: null,
        cursor: (latestSequence: sequence, nextBackfillSequence: sequence - 1),
      );
    }

    await store.clearLocalHistory();
    await expectLater(
      store.commitPage(
        deviceId: _deviceId,
        generation: _generation,
        blocks: [_block(5)],
        expectedCurrentGeneration: _generation,
        expectedCursor: (latestSequence: 6, nextBackfillSequence: 5),
        cursor: (latestSequence: 6, nextBackfillSequence: 4),
      ),
      throwsStateError,
    );
    await store.close();
    store = await HitLogStore.open(databaseFactoryFfi, databasePath);
    expect((await store.readLog(_deviceId)).blocks, isEmpty);
    expect((await store.readLog('another-frame')).blocks, isEmpty);
    expect(await store.readCursor(_deviceId, _generation), (
      latestSequence: 6,
      nextBackfillSequence: 0,
    ));
    expect(await store.readCursor(_deviceId, previous), (
      latestSequence: 1,
      nextBackfillSequence: 0,
    ));

    frame.blocks.add(_block(7));
    await newSync().sync(onPageCommitted: ignorePage);
    expect(requests.single.direction, HitLogDirection.ascending);
    expect(requests.single.fromSequence, 7);
    expect((await store.readLog(_deviceId)).blocks.single.block.sequence, 7);
  });

  test(
    'newest page survives a drop and reopen, then new blocks precede backfill',
    () async {
      await expectLater(
        newSync().sync(
          onPageCommitted: (generation) async {
            expect(generation, _generation);
            expect(
              (await store.readLog(_deviceId)).blocks.single.block.sequence,
              6,
            );
            frame.connected = false;
          },
        ),
        throwsA(isA<SimulatedHitLogLinkLost>()),
      );
      expect(requests.first.direction, HitLogDirection.descending);
      expect((requests.first.fromSequence, requests.first.toSequence), (6, 1));
      await store.close();
      store = await HitLogStore.open(databaseFactoryFfi, databasePath);
      expect(await store.readCursor(_deviceId, _generation), (
        latestSequence: 6,
        nextBackfillSequence: 5,
      ));
      frame
        ..connected = true
        ..blocks = _range(1, 8);
      requests.clear();
      await newSync().sync(onPageCommitted: ignorePage);
      expect(
        requests.map((request) => (request.direction, request.fromSequence)),
        [
          (HitLogDirection.ascending, 7),
          (HitLogDirection.ascending, 8),
          (HitLogDirection.descending, 5),
          (HitLogDirection.descending, 4),
          (HitLogDirection.descending, 3),
          (HitLogDirection.descending, 2),
          (HitLogDirection.descending, 1),
        ],
      );
      expect(await store.readCursor(_deviceId, _generation), (
        latestSequence: 8,
        nextBackfillSequence: 0,
      ));
      expect(
        (await store.readLog(
          _deviceId,
        )).blocks.map((entry) => entry.block.sequence),
        [1, 2, 3, 4, 5, 6, 7, 8],
      );
    },
  );

  test(
    'reconnecting during a pending response does not commit the old session',
    () async {
      var connectionRevision = 4;
      beforePage = (_) => connectionRevision += 2;
      await expectLater(
        newSync().sync(
          onPageCommitted: ignorePage,
          sessionIsCurrent: () => connectionRevision == 4,
        ),
        throwsA(isA<HitLogSessionEnded>()),
      );
      expect(requests, hasLength(1));
      expect(await store.readCursor(_deviceId, _generation), isNull);
      expect((await store.readLog(_deviceId)).blocks, isEmpty);

      beforePage = null;
      await newSync().sync(onPageCommitted: ignorePage);
      expect((await store.readLog(_deviceId)).blocks, hasLength(6));
    },
  );

  test(
    'retention races restart ascending and can end descending cleanly',
    () async {
      frame.blocks = _range(1, 3);
      await expectLater(
        newSync().sync(onPageCommitted: (_) async => frame.connected = false),
        throwsA(isA<SimulatedHitLogLinkLost>()),
      );
      frame
        ..connected = true
        ..blocks = _range(1, 6);
      requests.clear();
      beforePage = (request) {
        if (request.direction == HitLogDirection.ascending &&
            request.fromSequence == 4) {
          frame.blocks = _range(5, 6);
        }
      };
      await newSync().sync(onPageCommitted: ignorePage);
      expect(requests.map((request) => request.fromSequence), [4, 5, 6]);
      expect(
        (await store.readLog(
          _deviceId,
        )).blocks.map((entry) => entry.block.sequence),
        [3, 5, 6],
      );
      expect(await store.readCursor(_deviceId, _generation), (
        latestSequence: 6,
        nextBackfillSequence: 0,
      ));

      frame.generation += BigInt.one;
      frame.blocks = _range(1, 5);
      beforePage = (request) {
        if (request.direction == HitLogDirection.descending &&
            request.fromSequence == 4) {
          frame.blocks = _range(5, 5);
        }
      };
      await newSync().sync(onPageCommitted: ignorePage);
      expect(await store.readCursor(_deviceId, frame.generation), (
        latestSequence: 5,
        nextBackfillSequence: 0,
      ));
    },
  );

  test(
    'generation reset keeps old records and starts with the new newest page',
    () async {
      await newSync().sync(onPageCommitted: ignorePage);
      frame.blocks = _range(1, 8);
      final newGeneration = _generation + BigInt.one;
      beforePage = (request) {
        if (request.generation == _generation) {
          frame
            ..generation = newGeneration
            ..blocks = _range(1, 2);
        }
      };
      requests.clear();
      await newSync().sync(onPageCommitted: ignorePage);
      final cached = await store.readLog(_deviceId);
      expect(cached.generation, newGeneration);
      expect(
        cached.blocks.where((entry) => entry.generation == _generation).length,
        6,
      );
      expect(
        cached.blocks
            .where((entry) => entry.generation == newGeneration)
            .length,
        2,
      );
      expect(
        requests.map(
          (request) =>
              (request.generation, request.direction, request.fromSequence),
        ),
        [
          (_generation, HitLogDirection.ascending, 7),
          (newGeneration, HitLogDirection.descending, 2),
          (newGeneration, HitLogDirection.descending, 1),
        ],
      );
      expect(
        projectHitLog(cached)
            .forDay(DateTime.utc(2026, 3, 1, 0, 0, 9).toLocal())
            .any(
              (event) =>
                  event.previousGeneration &&
                  event.logGeneration == _generation,
            ),
        isTrue,
      );
    },
  );

  test(
    'duplicate page is idempotent and conflicting block rolls back page and cursor',
    () async {
      const firstCursor = (latestSequence: 1, nextBackfillSequence: 0);
      Future<void> save(
        Iterable<HitLogBlock> blocks,
        HitLogCursor? expected,
        HitLogCursor next,
      ) => store.commitPage(
        deviceId: _deviceId,
        generation: _generation,
        blocks: blocks,
        expectedCurrentGeneration: expected == null ? null : _generation,
        expectedCursor: expected,
        cursor: next,
      );
      await save([_block(1)], null, firstCursor);
      await save([_block(1)], firstCursor, firstCursor);
      await expectLater(
        save(
          [_block(2), _block(1, species: 43)],
          firstCursor,
          (latestSequence: 2, nextBackfillSequence: 0),
        ),
        throwsFormatException,
      );
      expect((await store.readLog(_deviceId)).blocks.single.block.sequence, 1);
      expect(await store.readCursor(_deviceId, _generation), firstCursor);
      expect((await store.readLog('different-device')).blocks, isEmpty);
    },
  );

  test(
    'another session switching generations invalidates a delayed page',
    () async {
      await newSync().sync(onPageCommitted: ignorePage);
      frame.blocks = _range(1, 7);
      final replacement = SimulatedHitLog(
        generation: _generation + BigInt.one,
        blocks: [_block(1)],
      );
      final newSession = HitLogSynchronizer(
        deviceId: _deviceId,
        client: HitLogProtocolClient(replacement.exchange),
        store: store,
      );
      final oldSession = HitLogSynchronizer(
        deviceId: _deviceId,
        client: HitLogProtocolClient((request) async {
          final oldResponse = await frame.exchange(request);
          if (HitLogWire.decodeMessage(request).type ==
              HitLogMessageType.readPage) {
            await newSession.sync(onPageCommitted: ignorePage);
          }
          return oldResponse;
        }),
        store: store,
      );
      await expectLater(
        oldSession.sync(onPageCommitted: ignorePage),
        throwsStateError,
      );
      final afterReset = await store.readLog(_deviceId);
      expect(afterReset.generation, replacement.generation);
      expect(
        afterReset.blocks.where((row) => row.generation == _generation),
        hasLength(6),
      );
      expect(
        (await store.readCursor(_deviceId, _generation))!.latestSequence,
        6,
      );
      await expectLater(
        newSync().sync(onPageCommitted: ignorePage),
        throwsStateError,
      );
    },
  );

  test('SQLite restores every block across query batches', () async {
    final fixture = _range(1, 513);
    await store.commitPage(
      deviceId: _deviceId,
      generation: _generation,
      blocks: fixture,
      expectedCurrentGeneration: null,
      expectedCursor: null,
      cursor: (latestSequence: 513, nextBackfillSequence: 0),
    );
    expect(
      (await store.readLog(_deviceId)).blocks.map((row) => row.block.sequence),
      fixture.map((block) => block.sequence),
    );
  });

  test(
    'unavailable read leaves both cursors in place and retry works',
    () async {
      final sync = newSync();
      await expectLater(
        sync.sync(onPageCommitted: (_) async => frame.available = false),
        throwsA(
          isA<HitLogProtocolFailure>().having(
            (error) => error.status,
            'status',
            HitLogStatus.unavailable,
          ),
        ),
      );
      expect(await store.readCursor(_deviceId, _generation), (
        latestSequence: 6,
        nextBackfillSequence: 5,
      ));
      frame.available = true;
      await sync.sync(onPageCommitted: ignorePage);
      expect(await store.readCursor(_deviceId, _generation), (
        latestSequence: 6,
        nextBackfillSequence: 0,
      ));
    },
  );

  test('projection tolerates 1 ms jitter but respects gaps and duration', () {
    for (final (hop, last) in [(1000, 3000), (3000, 9001)]) {
      final header = _block(1).bytes.sublist(0, 26);
      ByteData.sublistView(header).setUint16(16, hop, Endian.little);
      final bytes = Uint8List.fromList([
        ...header,
        0,
        1,
        42,
        for (final offset in [hop + 1, last]) ...[
          0x80 | (offset & 127),
          offset >> 7,
          1,
          42,
        ],
      ]);
      final log = StoredHitLog(
        generation: _generation,
        blocks: [StoredHitLogBlock(_generation, HitLogBlock.decode(bytes))],
      );
      final bird = deploymentSpecies[42];
      expect(projectHitLog(log).forSpecies(bird).map((e) => e.hitCount), [
        1,
        2,
      ]);
      expect(
        projectHitLog(
          log,
          maximumEventDuration: Duration(milliseconds: hop),
        ).forSpecies(bird),
        hasLength(3),
      );
    }
  });

  test(
    'projection caps continuous detections and preserves unknown UTC outside dates',
    () {
      final sample = StoredHitLog(
        generation: _generation,
        blocks: [
          for (final block in _range(1, 16))
            StoredHitLogBlock(_generation, block),
          StoredHitLogBlock(
            _generation,
            makeSimulatedBlock(sequence: 17, baseUtc: null, species: 211),
          ),
        ],
      );
      final events = projectHitLog(sample);
      final hits = events.firstBySpecies.values.firstWhere(
        (event) => event.bird.deploymentIndex == 42,
      );
      final windows = events.forSpecies(hits.bird);
      expect(windows.map((event) => event.hitCount), [7, 41]);
      expect(events.unconfirmed, hasLength(2));
      expect(
        events.unconfirmed.any((entry) => entry.bird.deploymentIndex == 211),
        isTrue,
      );
      expect(
        events.days.values
            .expand((entries) => entries)
            .every((event) => event.timeValid),
        isTrue,
      );
      expect(
        projectHitLog(
          sample,
          maximumEventDuration: const Duration(seconds: 6),
        ).forSpecies(hits.bird).map((event) => event.hitCount),
        List.filled(16, 3),
      );
    },
  );

  test(
    'projection uses the current catalog and coalesces parrotbill slots',
    () {
      final header = _block(1).bytes.sublist(0, 26);
      // Slot 52 is now the magpie. The parrotbill is present in both slots in
      // the first window and alternates slots in the next two windows.
      const windows = [
        0,
        3,
        52,
        191,
        205,
        0xb8,
        0x17,
        2,
        52,
        191,
        0xf0,
        0x2e,
        2,
        52,
        205,
      ];
      final log = StoredHitLog(
        generation: _generation,
        blocks: [
          StoredHitLogBlock(
            _generation,
            HitLogBlock.decode(Uint8List.fromList([...header, ...windows])),
          ),
        ],
      );
      final events = projectHitLog(log);
      expect(
        events.firstBySpecies.keys.map((bird) => bird.label),
        unorderedEquals(['喜鹊', '棕头鸦雀']),
      );
      expect(events.forSpecies(deploymentSpecies[52]).single.hitCount, 3);
      expect(events.forSpecies(deploymentSpecies[191]).single.hitCount, 3);
    },
  );
}
