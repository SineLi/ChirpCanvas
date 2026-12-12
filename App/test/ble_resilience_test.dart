import 'dart:async';
import 'dart:typed_data';

import 'package:chirpcanvas/android_ble_wire.dart';
import 'package:chirpcanvas/ble_frame.dart';
import 'package:chirpcanvas/ble_link.dart';
import 'package:chirpcanvas/frame_controller.dart';
import 'package:chirpcanvas/frame_location.dart';
import 'package:chirpcanvas/frame_page.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/hit_log_protocol.dart';
import 'package:chirpcanvas/hit_log_store.dart';
import 'package:chirpcanvas/home_page.dart';
import 'package:chirpcanvas/main.dart';
import 'package:chirpcanvas/privacy_policy.dart';
import 'package:chirpcanvas/simulated_hit_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

List<int> _deviceInfoPayload({bool supportsHistory = false}) {
  final bytes = Uint8List(32);
  bytes.setRange(0, 11, 'ChirpCanvas'.codeUnits);
  bytes.setRange(16, 21, '1.0.0'.codeUnits);
  if (supportsHistory) {
    ByteData.sublistView(bytes)
      ..setUint16(24, SimulatedHitLog.protocolVersion, Endian.little)
      ..setUint32(28, SimulatedHitLog.capabilities, Endian.little);
  }
  return bytes;
}

List<int> _locationPayload() => List<int>.filled(14, 0);

List<int> _planPayload() => [1, RecognitionScheduleMode.pauseWithin.index, 0];

List<int> _statusPayload([int recognition = 2]) => [
  recognition,
  1,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
];

void main() {
  testWidgets('connection badges react to BLE events and a silent frame', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'accepted_privacy_policy_version': privacyPolicyVersion,
      'first_launch_device_paired': true,
    });
    final preferences = await SharedPreferences.getInstance();
    final transport = _FakeBleTransport(savedAddress: 'AA:BB:CC:DD:EE:FF');
    addTearDown(transport.close);
    var statusRequests = 0;
    var responds = true;
    transport.onWrite = (link, request) async {
      switch (request.message[2]) {
        case 1:
        case 4:
          transport.reply(link, request, 0);
        case 2:
          transport.reply(link, request, 0, _deviceInfoPayload());
        case 5:
          transport.reply(link, request, 0, _locationPayload());
        case 9:
          transport.reply(link, request, 0, _planPayload());
        case 3:
          statusRequests++;
          if (responds) transport.reply(link, request, 0, _statusPayload());
      }
    };
    void expectConnectionLabel(Type page, String label) {
      expect(
        find.descendant(of: find.byType(page), matching: find.text(label)),
        findsWidgets,
      );
    }

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      ChirpCanvasApp(
        preferences: preferences,
        createFrame: ({required initiallyPaired, required savedLocation}) =>
            BleFrame(
              transport: transport,
              historyStore: null,
              readPhoneLocation: null,
            ),
      ),
    );
    try {
      await tester.pumpAndSettle();
      expectConnectionLabel(HomePage, '已连接');
      await tester.pump(const Duration(seconds: 5));
      expect(statusRequests, 2);
      expectConnectionLabel(HomePage, '已连接');

      transport.controller.add((link: transport._activeLink, bytes: null));
      await tester.idle();
      await tester.pump();
      expectConnectionLabel(HomePage, '未连接');
      await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
      await tester.pumpAndSettle();
      expectConnectionLabel(FramePage, '未连接');

      await tester.tap(find.text('重新连接'));
      await tester.pumpAndSettle();
      expectConnectionLabel(FramePage, '已连接');
      expect(statusRequests, 3);

      responds = false;
      await tester.pump(const Duration(seconds: 5));
      expect(statusRequests, 4);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expectConnectionLabel(FramePage, '未连接');

      responds = true;
      await tester.tap(find.text('重新连接'));
      await tester.pumpAndSettle();
      expectConnectionLabel(FramePage, '已连接');
      expect(statusRequests, 5);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      responds = false;
      await tester.pump(const Duration(seconds: 15));
      expect(statusRequests, 5);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(statusRequests, 6);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expectConnectionLabel(FramePage, '未连接');
      await tester.tap(find.widgetWithText(NavigationDestination, '首页'));
      await tester.pumpAndSettle();
      expectConnectionLabel(HomePage, '未连接');
      await tester.pump(const Duration(seconds: 15));
      expect(statusRequests, 6);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets(
    'foreground refresh keeps status and incremental history current',
    (tester) async {
      sqfliteFfiInit();
      final store = (await tester.runAsync(
        () =>
            HitLogStore.open(databaseFactoryFfiNoIsolate, inMemoryDatabasePath),
      ))!;
      addTearDown(store.close);
      final transport = _FakeBleTransport(savedAddress: 'AA:BB:CC:DD:EE:FF');
      addTearDown(transport.close);
      final day = DateTime(2026, 12, 1, 12);
      final hitLog = SimulatedHitLog(generation: BigInt.one, blocks: []);
      void addBlock(int sequence) {
        hitLog.blocks.add(
          makeSimulatedBlock(
            sequence: sequence,
            baseUtc: day.add(Duration(hours: sequence)).toUtc(),
            species: 14,
          ),
        );
      }

      addBlock(1);
      var recognition = 2;
      var boundsRequests = 0;
      final pageStarts = <int>[];
      transport.onWrite = (link, request) async {
        switch (request.message[2]) {
          case 1:
          case 4:
            transport.reply(link, request, 0);
          case 2:
            transport.reply(
              link,
              request,
              0,
              _deviceInfoPayload(supportsHistory: true),
            );
          case 5:
            transport.reply(link, request, 0, _locationPayload());
          case 9:
            transport.reply(link, request, 0, _planPayload());
          case 3:
            transport.reply(link, request, 0, _statusPayload(recognition));
          case 12:
          case 13:
            final message = HitLogWire.decodeMessage(request.message);
            if (message.type == HitLogMessageType.getBounds) {
              boundsRequests++;
            } else {
              pageStarts.add(
                HitLogWire.decodePageRequest(message.body).fromSequence,
              );
            }
            final response = HitLogWire.decodeMessage(
              await hitLog.exchange(request.message),
            );
            transport.reply(
              link,
              request,
              response.status.wireCode,
              response.body,
            );
        }
      };
      final frame = BleFrame(
        transport: transport,
        historyStore: store,
        readPhoneLocation: null,
      );
      List<int> visibleBlocks() => frame.log
          .forDay(day)
          .map((event) => event.eventSeq ~/ 65536)
          .toSet()
          .toList();
      try {
        await tester.idle();
        expect(frame.recognitionLabel, DeviceRecognition.running.label);
        recognition = 1;
        await tester.pump(const Duration(seconds: 5));
        expect(frame.recognitionLabel, DeviceRecognition.paused.label);
        expect(boundsRequests, 0);

        await tester.pump(const Duration(seconds: 10));
        expect(visibleBlocks(), [1]);
        expect(pageStarts, [1]);

        await tester.pump(const Duration(seconds: 15));
        expect(boundsRequests, 2);
        expect(pageStarts, [1]);

        addBlock(2);
        await tester.pump(const Duration(seconds: 15));
        expect(boundsRequests, 3);
        expect(pageStarts, [1, 2]);
        expect(visibleBlocks(), [2, 1]);

        frame.setForegroundRefreshActive(false);
        addBlock(3);
        recognition = 2;
        await tester.pump(const Duration(seconds: 30));
        expect(frame.recognitionLabel, DeviceRecognition.paused.label);
        expect(boundsRequests, 3);
        expect(visibleBlocks(), [2, 1]);

        frame.setForegroundRefreshActive(true);
        await tester.idle();
        expect(frame.recognitionLabel, DeviceRecognition.running.label);
        expect(boundsRequests, 4);
        expect(pageStarts, [1, 2, 3]);
        expect(visibleBlocks(), [3, 2, 1]);
      } finally {
        frame.dispose();
        await tester.idle();
      }
    },
  );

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
