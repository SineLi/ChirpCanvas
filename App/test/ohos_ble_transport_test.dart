import 'dart:async';

import 'package:chirpcanvas/android_ble_wire.dart';
import 'package:chirpcanvas/ble_link.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/ohos_ble_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
