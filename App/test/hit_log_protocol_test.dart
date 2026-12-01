import 'dart:typed_data';

import 'package:chirpcanvas/hit_log_block.dart';
import 'package:chirpcanvas/hit_log_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

// 本地《逐窗日志与同步验证》中的固件/Dart 共用 34 字节样例。
final _sample = Uint8List.fromList([
  0x01,
  0x01,
  0x2a,
  0x00,
  0x00,
  0x00,
  0x00,
  0xa8,
  0xda,
  0x76,
  0x9b,
  0x01,
  0x00,
  0x00,
  0xb8,
  0x0b,
  0xb8,
  0x0b,
  0x01,
  0x00,
  0x02,
  0x00,
  0x03,
  0x00,
  0x02,
  0x00,
  0x00,
  0x02,
  0x07,
  0x2a,
  0xb8,
  0x17,
  0x01,
  0x2a,
]);

void main() {
  test('firmware fixture decodes exactly into two hit windows', () {
    final block = HitLogBlock.decode(_sample);
    expect(block.sequence, 42);
    expect(block.utcTrusted, isTrue);
    expect(
      block.baseUtcMilliseconds,
      BigInt.from(DateTime.utc(2026).millisecondsSinceEpoch),
    );
    expect(block.windowMilliseconds, 3000);
    expect(block.hopMilliseconds, 3000);
    expect(
      (block.modelVersion, block.catalogVersion, block.rulesVersion),
      (1, 2, 3),
    );
    expect(block.windows.map((window) => window.offsetMilliseconds), [0, 3000]);
    expect(block.windows.map((window) => window.speciesIds), [
      [7, 42],
      [42],
    ]);
    expect(block.bytes, _sample);
  });

  test('unknown UTC retains offsets and accepts the full u32 magnitude', () {
    final encoded = Uint8List.fromList(_sample)
      ..[1] = 0
      ..fillRange(6, 14, 0)
      ..[16] = 0xe8
      ..[17] = 0x03;
    final block = HitLogBlock.decode(
      Uint8List.fromList([
        ...encoded.take(30),
        0xff,
        0xff,
        0xff,
        0xff,
        0x0f,
        1,
        42,
      ]),
    );
    expect(block.utcTrusted, isFalse);
    expect(block.baseUtcMilliseconds, BigInt.zero);
    expect(block.hopMilliseconds, 1000);
    expect(block.windows.last.offsetMilliseconds, 0xffffffff);
  });

  test('rejects bounds and pages missing a nonzero log generation', () {
    final missingGeneration = Uint8List(0);
    expect(
      () => HitLogWire.decodeBounds(missingGeneration),
      throwsFormatException,
    );
    expect(
      () => HitLogWire.decodePage(missingGeneration),
      throwsFormatException,
    );
    expect(
      () => HitLogWire.encodeBounds(HitLogBounds(BigInt.zero, 0, 0)),
      throwsFormatException,
    );
  });

  test('rejects malformed and noncanonical V1 blocks', () {
    final invalid = <Uint8List>[
      Uint8List.sublistView(_sample, 0, 33),
      Uint8List.fromList([..._sample, 0]),
      Uint8List.fromList(_sample)..[1] = 0,
      Uint8List.fromList(_sample)..[1] = 3,
      Uint8List.fromList(_sample)..[26] = 1,
      Uint8List.fromList(_sample)..[28] = 42,
      Uint8List.fromList([..._sample.take(26), 0x80, ..._sample.skip(26)]),
      Uint8List.fromList([..._sample.take(30), 0, ..._sample.skip(32)]),
    ];
    for (final bytes in invalid) {
      expect(() => HitLogBlock.decode(bytes), throwsFormatException);
    }
  });

  test(
    'capability and request bytes follow V2 and preserve all generation bits',
    () {
      expect(frameLogSupport(1, 5), FrameLogSupport.legacySummaries);
      expect(frameLogSupport(2, 1), FrameLogSupport.legacySummaries);
      expect(frameLogSupport(2, 0), FrameLogSupport.none);
      expect(frameLogSupport(2, 4), FrameLogSupport.hitWindows);
      expect(frameLogSupport(3, 4), FrameLogSupport.hitWindows);
      final generation = BigInt.parse('ffeeddccbbaa0099', radix: 16);
      final body = HitLogWire.encodePageRequest(
        HitLogPageRequest(
          generation: generation,
          fromSequence: 42,
          toSequence: 33,
          direction: HitLogDirection.descending,
        ),
      );
      final encoded = HitLogWire.encodeMessage(
        HitLogMessage(
          0x1234,
          HitLogMessageType.readPage,
          HitLogStatus.ok,
          body,
        ),
      );
      expect(encoded, [
        0x34,
        0x12,
        13,
        0,
        0x09,
        0x99,
        0,
        0xaa,
        0xbb,
        0xcc,
        0xdd,
        0xee,
        0xff,
        0x10,
        42,
        0x18,
        33,
        0x20,
        1,
      ]);
      final request = HitLogWire.decodePageRequest(
        HitLogWire.decodeMessage(encoded).body,
      );
      expect(request.generation, generation);
      expect(request.fromSequence, 42);
      expect(request.toSequence, 33);
      expect(request.direction, HitLogDirection.descending);
    },
  );

  test('client handles bounds, full blocks and recovery statuses', () async {
    final generation = BigInt.parse('18446744073709551615');
    final bounds = HitLogBounds(generation, 42, 50);
    var page = HitLogPage(bounds, 43, [HitLogBlock.decode(_sample)]);
    var status = HitLogStatus.ok;
    final client = HitLogProtocolClient((requestBytes) async {
      final request = HitLogWire.decodeMessage(requestBytes);
      final getBounds = request.type == HitLogMessageType.getBounds;
      if (getBounds) expect(request.body, isEmpty);
      return HitLogWire.encodeMessage(
        HitLogMessage(
          request.requestId,
          request.type,
          getBounds ? HitLogStatus.ok : status,
          getBounds
              ? HitLogWire.encodeBounds(bounds)
              : HitLogWire.encodePage(page),
        ),
      );
    });
    final readBounds = await client.getBounds();
    expect(readBounds.generation, generation);
    expect(readBounds.oldestSequence, 42);
    expect(readBounds.newestSequence, 50);
    HitLogPageRequest request(BigInt generation, int from) => HitLogPageRequest(
      generation: generation,
      fromSequence: from,
      toSequence: 46,
      direction: HitLogDirection.ascending,
    );

    expect(
      (await client.readPage(request(generation, 42))).page.nextSequence,
      43,
    );
    final firstBlock = page.blocks.single;
    for (final invalidPage in [
      HitLogPage(bounds, 42, [firstBlock]),
      HitLogPage(bounds, 45, [firstBlock]),
      HitLogPage(bounds, 0, [firstBlock]),
      HitLogPage(bounds, 0, const []),
    ]) {
      page = invalidPage;
      await expectLater(
        client.readPage(request(generation, 42)),
        throwsFormatException,
      );
    }
    status = HitLogStatus.expired;
    page = HitLogPage(bounds, 0, const []);
    expect(
      (await client.readPage(request(generation, 41))).status,
      HitLogStatus.expired,
    );
    status = HitLogStatus.reset;
    expect(
      (await client.readPage(request(generation - BigInt.one, 42))).status,
      HitLogStatus.reset,
    );
    status = HitLogStatus.unavailable;
    await expectLater(
      client.readPage(request(generation, 42)),
      throwsA(
        isA<HitLogProtocolFailure>().having(
          (failure) => failure.status,
          'status',
          status,
        ),
      ),
    );
  });
}
