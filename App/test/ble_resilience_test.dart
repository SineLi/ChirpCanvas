import 'dart:async';
import 'dart:typed_data';

import 'package:chirpcanvas/android_ble_wire.dart';
import 'package:chirpcanvas/ble_frame.dart';
import 'package:chirpcanvas/ble_link.dart';
import 'package:chirpcanvas/frame_controller.dart';
import 'package:chirpcanvas/frame_location.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBleTransport extends BleGattTransport {
  _FakeBleTransport({this.chooser = false, this.savedAddress});

  final bool chooser;
  String? savedAddress;
  final Uint8List ownerBytes = Uint8List.fromList(
    List<int>.generate(16, (index) => index + 1),
  );
  final controller = StreamController<BleLinkEvent>.broadcast();
  final connectCalls = <({String address, bool allowDeviceChooser})>[];
  final requests = <({int type, Uint8List body})>[];
  int disconnectCalls = 0;
  int _nextLink = 0;
  int _activeLink = 0;

  Future<int> Function(String address, bool allowDeviceChooser)? onConnect;
  Future<void> Function(int link, BleSerialFrame frame)? onWrite;

  @override
  bool get usesDeviceChooser => chooser;

  @override
  Stream<BleLinkEvent> get events => controller.stream;

  @override
  Future<List<PairingCandidate>> scan() async => const [];

  @override
  Future<Uint8List> owner() async => ownerBytes;

  @override
  Future<String?> boundAddress() async => savedAddress;

  @override
  Future<void> rememberAddress(String address) async {
    savedAddress = address;
  }

  @override
  Future<int> connect(String address, {bool allowDeviceChooser = false}) async {
    connectCalls.add((
      address: address,
      allowDeviceChooser: allowDeviceChooser,
    ));
    if (onConnect case final handler?) {
      return _activeLink = await handler(address, allowDeviceChooser);
    }
    return _activeLink = ++_nextLink;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final decoded = BleSerialFrameDecoder().add(bytes).single;
    final type = decoded.message[2];
    final body = Uint8List.sublistView(decoded.message, 4);
    requests.add((type: type, body: body));
    final handler = onWrite;
    if (handler != null) {
      await handler(_activeLink, decoded);
    }
  }

  void reply(int link, BleSerialFrame frame, int status, [List<int>? payload]) {
    final message = Uint8List.fromList([
      frame.message[0],
      frame.message[1],
      frame.message[2],
      status,
      if (payload != null) ...payload,
    ]);
    final encoded = BleSerialFrame(frame.sequence, message).encode();
    scheduleMicrotask(() {
      if (!controller.isClosed) {
        controller.add((link: link, bytes: encoded));
      }
    });
  }

  Future<void> close() => controller.close();
}

List<int> _deviceInfoPayload() {
  final bytes = Uint8List(32);
  bytes.setRange(0, 11, 'ChirpCanvas'.codeUnits);
  bytes.setRange(16, 21, '1.0.0'.codeUnits);
  return bytes;
}

List<int> _locationPayload() => List<int>.filled(14, 0);

List<int> _planPayload() => [1, RecognitionScheduleMode.pauseWithin.index, 0];

List<int> _statusPayload() => [2, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0];

void main() {
  test('BleLink rejects early disconnect arriving during connect()', () async {
    final transport = _FakeBleTransport();
    addTearDown(transport.close);
    transport.onConnect = (address, allowDeviceChooser) async {
      transport.controller.add((link: 3, bytes: null));
      return 3;
    };

    var dropped = 0;
    final link = BleLink(transport, () => dropped++);
    addTearDown(link.dispose);

    await expectLater(
      link.connect('AA:BB:CC:DD:EE:FF'),
      throwsA(FramePairingFailure.connectionFailed),
    );
    expect(link.isConnected, isFalse);
    expect(transport.disconnectCalls, 1);
    expect(dropped, 0);
  });

  test('BleLink aborts in-flight connect() when disconnect() wins', () async {
    final transport = _FakeBleTransport();
    addTearDown(transport.close);
    final pendingConnect = Completer<int>();
    transport.onConnect = (_, _) => pendingConnect.future;

    final link = BleLink(transport, () {});
    addTearDown(link.dispose);

    final connecting = link.connect('AA:BB:CC:DD:EE:FF');
    await Future<void>.delayed(Duration.zero);
    await link.disconnect();
    pendingConnect.complete(4);

    await expectLater(
      connecting,
      throwsA(FramePairingFailure.connectionFailed),
    );
    expect(link.isConnected, isFalse);
  });

  test(
    'Web chooser transport stays disconnected after refresh and reconnects manually without pairing code',
    () async {
      final transport = _FakeBleTransport(
        chooser: true,
        savedAddress: 'web-device-1',
      );
      addTearDown(transport.close);
      var chooserAttempts = 0;
      transport.onConnect = (address, allowDeviceChooser) async {
        if (!allowDeviceChooser) {
          throw FramePairingFailure.noRadioDevices;
        }
        chooserAttempts++;
        if (chooserAttempts == 1) {
          throw FramePairingFailure.selectionCanceled;
        }
        return 1;
      };
      transport.onWrite = (link, frame) async {
        switch (frame.message[2]) {
          case 1: // bind
          case 4: // syncTime
            transport.reply(link, frame, 0);
          case 2: // getDeviceInfo
            transport.reply(link, frame, 0, _deviceInfoPayload());
          case 5: // getLocation
            transport.reply(link, frame, 0, _locationPayload());
          case 9: // getPlan
            transport.reply(link, frame, 0, _planPayload());
          case 3: // getStatus
            transport.reply(link, frame, 0, _statusPayload());
        }
      };

      final frame = BleFrame(
        transport: transport,
        historyStore: null,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(frame.connection, FrameConnection.disconnected);
      expect(transport.connectCalls, hasLength(1));
      expect(transport.connectCalls.first.allowDeviceChooser, isFalse);

      await expectLater(
        frame.reconnect(),
        throwsA(FramePairingFailure.selectionCanceled),
      );
      expect(frame.connection, FrameConnection.disconnected);

      await frame.reconnect();
      expect(frame.connection, FrameConnection.connected);
      expect(transport.connectCalls.last.allowDeviceChooser, isTrue);
      final bindRequest = transport.requests.firstWhere((req) => req.type == 1);
      expect(bindRequest.body, transport.ownerBytes);
    },
  );

  test(
    'BleFrame normalizes write, rollback, and unexpected transport failures',
    () async {
      final transport = _FakeBleTransport(savedAddress: 'AA:BB:CC:DD:EE:FF');
      addTearDown(transport.close);
      var failLocationWriteWithInvalid = false;
      var failPlanReadbackWithBadLength = false;
      var failNextWriteWithTransportError = false;

      transport.onWrite = (link, frame) async {
        if (failNextWriteWithTransportError) {
          failNextWriteWithTransportError = false;
          throw StateError('raw JS GATT failure');
        }
        switch (frame.message[2]) {
          case 1:
          case 4:
          case 8:
            transport.reply(link, frame, 0);
          case 2:
            transport.reply(link, frame, 0, _deviceInfoPayload());
          case 5:
            if (failLocationWriteWithInvalid) {
              transport.reply(link, frame, 5);
            } else {
              transport.reply(link, frame, 0, _locationPayload());
            }
          case 6:
            if (failLocationWriteWithInvalid) {
              transport.reply(link, frame, 4);
            } else {
              transport.reply(link, frame, 0);
            }
          case 9:
            if (failPlanReadbackWithBadLength) {
              transport.reply(link, frame, 0, [1]);
            } else {
              transport.reply(link, frame, 0, _planPayload());
            }
          case 10:
            transport.reply(link, frame, 0);
          case 3:
            transport.reply(link, frame, 0, _statusPayload());
        }
      };

      final frame = BleFrame(
        transport: transport,
        historyStore: null,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(frame.isConnected, isTrue);

      failLocationWriteWithInvalid = true;
      await expectLater(
        frame.setLocation(FrameLocation.defaultDemoLocation),
        throwsA(FrameWriteFailure.invalidLocation),
      );
      failLocationWriteWithInvalid = false;

      failPlanReadbackWithBadLength = true;
      await expectLater(
        frame.setRecognitionSchedule(const [
          RecognitionWindow(
            TimeOfDay(hour: 8, minute: 0),
            TimeOfDay(hour: 9, minute: 0),
          ),
        ]),
        throwsA(FramePairingFailure.connectionFailed),
      );
      failPlanReadbackWithBadLength = false;

      failNextWriteWithTransportError = true;
      await expectLater(
        frame.setRecognitionStopped(true),
        throwsA(FramePairingFailure.connectionFailed),
      );
    },
  );
}
