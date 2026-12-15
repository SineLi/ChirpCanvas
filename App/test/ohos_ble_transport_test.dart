import 'dart:async';

import 'package:chirpcanvas/android_ble_wire.dart';
import 'package:chirpcanvas/ble_frame.dart';
import 'package:chirpcanvas/ble_link.dart';
import 'package:chirpcanvas/frame_controller.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/hit_log_protocol.dart';
import 'package:chirpcanvas/hit_log_store.dart';
import 'package:chirpcanvas/ohos_ble_transport.dart';
import 'package:chirpcanvas/simulated_hit_log.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();

  tearDown(() {
    messenger.setMockMethodCallHandler(ohosBleMethods, null);
    messenger.setMockMessageHandler(ohosBleEvents.name, null);
  });

  test('maps scan results and throws noRadioDevices when empty', () async {
    var scanCount = 0;
    messenger.setMockMethodCallHandler(ohosBleMethods, (call) async {
      expect(call.method, 'scan');
      if (scanCount++ == 0) {
        return [
          {'address': 'E4:41:6B:4B:FE:02', 'name': 'ChirpCanvas-01'},
          {'address': '11:22:33:44:55:66', 'name': 'E104-BT5005A'},
        ];
      }
      return <Object?>[];
    });

    final transport = OhosBleTransport();
    final found = await transport.scan();
    expect(found, hasLength(2));
    expect(found[0].id, 'E4:41:6B:4B:FE:02');
    expect(found[0].name, 'ChirpCanvas-01');
    expect(found[0].subtitle, 'E4:41:6B:4B:FE:02');
    expect(found[1].id, '11:22:33:44:55:66');
    expect(found[1].name, 'E104-BT5005A');

    await expectLater(
      transport.scan(),
      throwsA(FramePairingFailure.noRadioDevices),
    );
  });

  test('maps OHOS BLE platform errors to pairing failures', () async {
    final codes = <String, FramePairingFailure>{
      'permissionDenied': FramePairingFailure.permissionDenied,
      'bluetoothOff': FramePairingFailure.bluetoothOff,
      'notFound': FramePairingFailure.noRadioDevices,
      'qrAddressUnavailable': FramePairingFailure.qrAddressUnavailable,
      'identityUnverified': FramePairingFailure.boundFrameNotVerified,
      'cancelled': FramePairingFailure.selectionCanceled,
      'busy': FramePairingFailure.connectionFailed,
      'writeFailed': FramePairingFailure.connectionFailed,
    };
    final transport = OhosBleTransport();
    for (final entry in codes.entries) {
      messenger.setMockMethodCallHandler(ohosBleMethods, (_) async {
        throw PlatformException(code: entry.key);
      });
      await expectLater(transport.scan(), throwsA(entry.value));
    }

    messenger.setMockMethodCallHandler(ohosBleMethods, null);
    await expectLater(
      transport.scan(),
      throwsA(FramePairingFailure.connectionFailed),
    );
  });

  test(
    'OHOS rediscovery protects the original binding and cancels late results',
    () async {
      const binding = 'E4:41:6B:4B:FE:02';
      sqfliteFfiInit();
      final store = await HitLogStore.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      );
      addTearDown(store.close);
      final day = DateTime(2026, 12, 1, 12);
      final oldBlock = makeSimulatedBlock(
        sequence: 1,
        baseUtc: day,
        species: 14,
      );
      final newBlock = makeSimulatedBlock(
        sequence: 2,
        baseUtc: day.add(const Duration(hours: 1)),
        species: 14,
      );
      final deviceLog = SimulatedHitLog(
        generation: BigInt.one,
        blocks: [oldBlock, newBlock],
      );
      await store.commitPage(
        deviceId: binding,
        generation: deviceLog.generation,
        blocks: [oldBlock],
        expectedCurrentGeneration: null,
        expectedCursor: null,
        cursor: (latestSequence: 1, nextBackfillSequence: 0),
      );
      final owner = Uint8List.fromList(List<int>.filled(16, 1));
      final requests = <int>[];
      var bound = true;
      var verifiedAddress = false;
      var ownerAccepted = true;
      var mappingWrites = 0;
      final bootConnect = Completer<void>();
      Completer<int>? pendingScan;
      Completer<void>? scanning;
      var linkId = 0;
      messenger.setMockMessageHandler(
        ohosBleEvents.name,
        (_) async => codec.encodeSuccessEnvelope(null),
      );
      messenger.setMockMethodCallHandler(ohosBleMethods, (call) async {
        switch (call.method) {
          case 'owner':
            return owner;
          case 'boundAddress':
            return binding;
          case 'bindingIdentity':
            return null;
          case 'restoreConnection':
            bootConnect.complete();
            throw PlatformException(code: 'identityUnverified');
          case 'rediscover':
            expect(call.arguments, binding);
            if (pendingScan case final scan?) {
              scanning!.complete();
              return scan.future;
            }
            if (!verifiedAddress) {
              throw PlatformException(code: 'identityUnverified');
            }
            return ++linkId;
          case 'connectNearby':
            expect(call.arguments, '11:22:33:44:55:66');
            scanning!.complete();
            return pendingScan!.future;
          case 'rememberConnectionMapping':
            expect(call.arguments, [binding, null]);
            mappingWrites++;
            return null;
          case 'disconnect':
            return null;
          case 'write':
            final request = BleSerialFrameDecoder()
                .add(call.arguments as Uint8List)
                .single;
            final command = request.message[2];
            requests.add(command);
            if (command == 1) expect(request.message.sublist(4), owner);
            final Uint8List reply;
            if (command == HitLogMessageType.getBounds.wireCode ||
                command == HitLogMessageType.readPage.wireCode) {
              reply = await deviceLog.exchange(request.message);
            } else {
              final info = Uint8List(32)
                ..[24] = SimulatedHitLog.protocolVersion
                ..[28] = SimulatedHitLog.capabilities;
              final body = switch (command) {
                1 || 14 => <int>[],
                2 => info,
                3 => [2, 0, 0, if (bound) 1 else 0, ...List<int>.filled(8, 0)],
                5 => List<int>.filled(14, 0),
                9 => [1, 0, 0],
                _ => fail('Unexpected command $command'),
              };
              reply = Uint8List.fromList([
                ...request.message.take(3),
                if (command == 14)
                  1
                else if (command == 1 && !ownerAccepted)
                  2
                else
                  0,
                ...body,
              ]);
            }
            final framed = BleSerialFrame(request.sequence, reply).encode();
            scheduleMicrotask(
              () => messenger.handlePlatformMessage(
                ohosBleEvents.name,
                codec.encodeSuccessEnvelope(<Object?>[linkId, framed]),
                (_) {},
              ),
            );
            return null;
          default:
            fail('Unexpected method ${call.method}');
        }
      });
      final frame = BleFrame(
        transport: OhosBleTransport(),
        historyStore: store,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await bootConnect.future;
      await Future<void>.delayed(Duration.zero);
      expect(frame.canRediscover, isTrue);
      expect(frame.connection, FrameConnection.disconnected);
      expect(frame.log.forDay(day), isNotEmpty);

      await expectLater(
        frame.rediscover(),
        throwsA(FramePairingFailure.boundFrameNotVerified),
      );
      expect(requests, isEmpty);
      expect(mappingWrites, 0);

      pendingScan = Completer<int>();
      scanning = Completer<void>();
      final abandonedPairing = expectLater(
        frame.pairingTransport.pair(
          const PairingCandidate(
            '11:22:33:44:55:66',
            'ChirpCanvas-AAAA',
            confirmationCode: '000000',
          ),
        ),
        throwsA(FramePairingFailure.selectionCanceled),
      );
      await scanning.future;
      await frame.pairingTransport.cancelPairing();
      pendingScan.complete(++linkId);
      await abandonedPairing;
      pendingScan = null;
      expect(requests, isEmpty);
      expect(mappingWrites, 0);

      pendingScan = Completer<int>();
      scanning = Completer<void>();
      final cancelled = expectLater(
        frame.rediscover(),
        throwsA(FramePairingFailure.selectionCanceled),
      );
      await scanning.future;
      await frame.cancelRediscovery();
      pendingScan.complete(++linkId);
      await cancelled;
      pendingScan = null;
      expect(requests, isEmpty);
      expect(mappingWrites, 0);

      verifiedAddress = true;
      bound = false;
      await expectLater(
        frame.rediscover(),
        throwsA(FramePairingFailure.boundFrameNotVerified),
      );
      expect(requests, [14, 3]);
      expect(mappingWrites, 0);

      requests.clear();
      bound = true;
      ownerAccepted = false;
      await expectLater(
        frame.rediscover(),
        throwsA(FramePairingFailure.boundFrameNotVerified),
      );
      expect(requests, [14, 3, 1]);
      expect(mappingWrites, 0);

      requests.clear();
      ownerAccepted = true;
      await frame.rediscover();
      expect(requests, [14, 3, 1, 2, 5, 9, 3]);
      expect(mappingWrites, 1);
      expect(frame.connection, FrameConnection.connected);
      await frame.syncHistory();
      await frame.syncHistory();
      expect(requests.skip(7), [12, 13, 12]);
      expect(
        (await store.readLog(
          binding,
        )).blocks.map((record) => record.block.sequence),
        [1, 2],
      );
      expect(await store.readCursor(binding, deviceLog.generation), (
        latestSequence: 2,
        nextBackfillSequence: 0,
      ));
    },
  );

  test(
    'forwards owner, address persistence, connect, write, and events',
    () async {
      final ownerBytes = Uint8List.fromList(
        List<int>.generate(16, (i) => i + 1),
      );
      String? remembered;
      final written = <Uint8List>[];
      var disconnectedCalls = 0;

      messenger.setMockMethodCallHandler(ohosBleMethods, (call) async {
        switch (call.method) {
          case 'owner':
            return ownerBytes;
          case 'boundAddress':
            return remembered;
          case 'rememberAddress':
            remembered = call.arguments as String;
            return null;
          case 'connect':
            expect(call.arguments, 'E4:41:6B:4B:FE:02');
            return 7;
          case 'write':
            final payload = call.arguments as Uint8List;
            written.add(payload);
            final decoded = BleSerialFrameDecoder().add(payload).single;
            final reply = Uint8List.fromList([
              decoded.message[0],
              decoded.message[1],
              decoded.message[2],
              0,
              0xaa,
              0xbb,
            ]);
            final framed = BleSerialFrame(decoded.sequence, reply).encode();
            scheduleMicrotask(() {
              messenger.handlePlatformMessage(
                ohosBleEvents.name,
                codec.encodeSuccessEnvelope(<Object?>[7, framed]),
                (_) {},
              );
            });
            return null;
          case 'disconnect':
            disconnectedCalls++;
            return null;
          default:
            fail('Unexpected method ${call.method}');
        }
      });

      messenger.setMockMessageHandler(ohosBleEvents.name, (message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'listen' || call.method == 'cancel') {
          return codec.encodeSuccessEnvelope(null);
        }
        return null;
      });

      var linkDrops = 0;
      final transport = OhosBleTransport();
      final link = BleLink(transport, () => linkDrops++);
      addTearDown(link.dispose);

      expect(await link.owner(), ownerBytes);
      expect(await link.boundAddress(), isNull);
      await link.rememberAddress('E4:41:6B:4B:FE:02');
      expect(await link.boundAddress(), 'E4:41:6B:4B:FE:02');

      await link.connect('E4:41:6B:4B:FE:02');
      expect(link.isConnected, isTrue);

      final body = await link.request(2);
      expect(body, Uint8List.fromList([0xaa, 0xbb]));
      expect(written, hasLength(1));

      messenger.handlePlatformMessage(
        ohosBleEvents.name,
        codec.encodeSuccessEnvelope(<Object?>[7, null]),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(link.isConnected, isFalse);
      expect(linkDrops, 1);

      await link.disconnect();
      expect(disconnectedCalls, 1);
    },
  );
}
