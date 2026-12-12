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
  Future<void> Function()? beforeRememberAddress;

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

  String? pendingDevice;

  @override
  Future<String> stagePairing(String? identity) async =>
      pendingDevice = identity!;

  @override
  Future<String?> pendingPairing(String? identity) async =>
      pendingDevice == identity ? identity : null;

  @override
  Future<void> discardPairing(String? identity) async {
    if (pendingDevice == identity) pendingDevice = null;
  }

  @override
  Future<void> commitPairing(String address, String? identity) async {
    await rememberAddress(address);
    await discardPairing(identity);
  }

  @override
  Future<void> rememberAddress(String address) async {
    if (beforeRememberAddress case final handler?) await handler();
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

class _RecoveryTransport extends _FakeBleTransport {
  String? savedIdentity;
  final pending = <String?, String>{};
  late String selectedAddress;
  bool failCommit = false;
  bool directRediscovery = false;
  List<PairingCandidate> nearby = [];
  final remapped = <String>[];

  @override
  bool get canRediscover => true;

  @override
  Future<List<PairingCandidate>> scan() async => nearby;

  @override
  Future<int> connect(String address, {bool allowDeviceChooser = false}) {
    selectedAddress = address;
    return super.connect(address, allowDeviceChooser: allowDeviceChooser);
  }

  @override
  Future<String?> bindingIdentity(String address) async => savedIdentity;

  @override
  Future<String> stagePairing(String? identity) async {
    return pending[identity] = identity == savedIdentity && savedAddress != null
        ? savedAddress!
        : selectedAddress;
  }

  @override
  Future<void> discardPairing(String? identity) async {
    pending.remove(identity);
  }

  @override
  Future<bool> hasPendingPairing() async =>
      pending.isNotEmpty || savedAddress != null;

  @override
  Future<String?> pendingPairing(String? identity) async =>
      pending[identity] ?? (identity == savedIdentity ? savedAddress : null);

  @override
  Future<void> commitPairing(String address, String? identity) async {
    if (failCommit) {
      failCommit = false;
      throw FramePairingFailure.connectionFailed;
    }
    savedAddress = address;
    savedIdentity = identity;
    pending.remove(identity);
  }

  @override
  Future<int> rediscover(String address) async {
    if (directRediscovery) return connect(address);
    throw FramePairingFailure.boundFrameNotVerified;
  }

  @override
  Future<void> rememberConnectionMapping(
    String address,
    String? identity,
  ) async {
    expect((address, identity), (savedAddress, savedIdentity));
    remapped.add(selectedAddress);
  }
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
  const original = '11:22:33:44:55:66';
  const replacement = '22:33:44:55:66:77';
  const neighbor = '33:44:55:66:77:88';
  const target = PairingCandidate(replacement, 'ChirpCanvas');
  const other = PairingCandidate(neighbor, 'ChirpCanvas');

  test(
    'OHOS checks the seventh peer and repairs its RTC only after owner authorization',
    () async {
      final transport = _RecoveryTransport()
        ..savedAddress = original
        ..savedIdentity = '0b' * 16
        ..nearby = [
          for (var i = 0; i < 6; i++)
            PairingCandidate('33:44:55:66:77:0$i', 'ChirpCanvas'),
          target,
        ];
      addTearDown(transport.close);
      transport.onConnect = (_, _) async =>
          throw FramePairingFailure.boundFrameNotVerified;
      final frame = BleFrame(
        transport: transport,
        historyStore: null,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await Future<void>.delayed(Duration.zero);
      transport.onConnect = null;
      var ownerAccepted = false;
      var syncAccepted = false;
      var timeValid = false;
      var acceptClock = false;
      transport.onWrite = (link, request) async {
        final matched = transport.selectedAddress == replacement;
        if (!matched) expect(request.message[2], 14);
        switch (request.message[2]) {
          case 14:
            transport.reply(
              link,
              request,
              0,
              List.filled(16, matched ? 11 : 22),
            );
          case 3:
            transport.reply(
              link,
              request,
              0,
              _statusPayload()..[1] = timeValid ? 1 : 0,
            );
          case 1:
            expect(request.message.skip(4), transport.ownerBytes);
            transport.reply(link, request, ownerAccepted ? 0 : 2);
          case 4:
            expect(request.message.length, 12);
            if (syncAccepted && acceptClock) timeValid = true;
            transport.reply(link, request, syncAccepted ? 0 : 5);
          case 2:
            transport.reply(link, request, 0, _deviceInfoPayload());
          case 5:
            transport.reply(link, request, 0, _locationPayload());
          case 9:
            transport.reply(link, request, 0, _planPayload());
        }
      };
      Future<void> rejected(
        FramePairingFailure reason,
        List<int> commands,
      ) async {
        transport.requests.clear();
        await expectLater(frame.rediscover(), throwsA(reason));
        expect(transport.requests.map((r) => r.type), [
          ...List.filled(7, 14),
          ...commands,
        ]);
        expect(frame.connection, FrameConnection.disconnected);
        expect(transport.remapped, isEmpty);
      }

      await rejected(FramePairingFailure.boundFrameNotVerified, [3, 1]);
      ownerAccepted = true;
      await rejected(FramePairingFailure.connectionFailed, [3, 1, 4]);
      syncAccepted = true;
      await rejected(FramePairingFailure.connectionFailed, [
        3,
        1,
        4,
        2,
        5,
        9,
        3,
      ]);
      acceptClock = true;
      transport.requests.clear();
      await frame.rediscover();
      expect(transport.requests.map((r) => r.type), [
        ...List.filled(7, 14),
        3,
        1,
        4,
        2,
        5,
        9,
        3,
      ]);
      expect(transport.remapped, [replacement]);
      expect(frame.isConnected, isTrue);
    },
  );

  test(
    'OHOS skips silent or malformed peers but stops on cancellation',
    () async {
      final transport = _RecoveryTransport()
        ..savedAddress = original
        ..savedIdentity = '0b' * 16
        ..directRediscovery = true
        ..nearby = [other, target];
      addTearDown(transport.close);
      transport.onConnect = (_, _) async =>
          throw FramePairingFailure.boundFrameNotVerified;
      final frame = BleFrame(
        transport: transport,
        historyStore: null,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await Future<void>.delayed(Duration.zero);
      transport.onConnect = null;
      transport.onWrite = (link, request) async {
        if (transport.selectedAddress != replacement) {
          expect(request.message[2], 14);
          if (transport.selectedAddress == neighbor) {
            final invalid = BleSerialFrame(
              request.sequence,
              Uint8List.fromList([0, 0, 14, 0]),
            );
            transport.controller.add((link: link, bytes: invalid.encode()));
          }
          return;
        }
        final body = switch (request.message[2]) {
          14 => List.filled(16, 11),
          3 => _statusPayload(),
          1 => <int>[],
          2 => _deviceInfoPayload(),
          5 => _locationPayload(),
          9 => _planPayload(),
          _ => fail('Unexpected write during recovery'),
        };
        transport.reply(link, request, 0, body);
      };
      final cancelled = expectLater(
        frame.rediscover(),
        throwsA(FramePairingFailure.selectionCanceled),
      );
      await Future<void>.delayed(Duration.zero);
      await frame.cancelRediscovery();
      await cancelled;
      expect(transport.requests.map((r) => r.type), [14]);
      transport.requests.clear();
      await frame.rediscover();
      expect(transport.requests.map((r) => r.type), [
        14,
        14,
        14,
        3,
        1,
        2,
        5,
        9,
        3,
      ]);
      expect(transport.remapped, [replacement]);
      expect(frame.connection, FrameConnection.connected);
    },
  );

  test(
    'OHOS reset with a changed alias requires the same identity and a fresh code',
    () async {
      final transport = _RecoveryTransport()
        ..savedAddress = original
        ..savedIdentity = '0b' * 16
        ..nearby = [target];
      addTearDown(transport.close);
      transport.onConnect = (_, _) async =>
          throw FramePairingFailure.boundFrameNotVerified;
      final frame = BleFrame(
        transport: transport,
        historyStore: null,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await Future<void>.delayed(Duration.zero);
      transport.onConnect = null;
      var bound = false;
      transport.onWrite = (link, request) async {
        final isTarget = transport.selectedAddress == replacement;
        if (!isTarget) expect(request.message[2], 14);
        switch (request.message[2]) {
          case 14:
            transport.reply(
              link,
              request,
              0,
              List.filled(16, isTarget ? 11 : 22),
            );
          case 3:
            transport.reply(
              link,
              request,
              0,
              _statusPayload()..[3] = bound ? 1 : 0,
            );
          case 1:
            expect(request.message.length, 26);
            bound = String.fromCharCodes(request.message.skip(20)) == '123456';
            transport.reply(link, request, bound ? 0 : 2);
          case 4:
            transport.reply(link, request, 0);
          case 2:
            transport.reply(link, request, 0, _deviceInfoPayload());
          case 5:
            transport.reply(link, request, 0, _locationPayload());
          case 9:
            transport.reply(link, request, 0, _planPayload());
        }
      };
      await expectLater(
        frame.rediscover(),
        throwsA(FramePairingFailure.pairingReset),
      );
      expect(frame.connection, FrameConnection.pairingError);
      expect(transport.requests.map((r) => r.type), [14, 3]);
      expect(transport.remapped, isEmpty);
      final pairing = frame.pairingTransport;
      await expectLater(
        pairing.resumePairing(other, pageIsCurrent: () => true),
        throwsA(FramePairingFailure.boundFrameNotVerified),
      );
      expect(frame.connection, FrameConnection.pairingError);
      expect(
        await pairing.resumePairing(target, pageIsCurrent: () => true),
        isFalse,
      );
      Future<void> submit(String code) => pairing.pair(
        PairingCandidate(target.id, target.name, confirmationCode: code),
      );
      await expectLater(
        submit('000000'),
        throwsA(FramePairingFailure.invalidConfirmationCode),
      );
      expect(frame.connection, FrameConnection.pairingError);
      expect(transport.pending, isEmpty);
      await submit('123456');
      expect(frame.connection, FrameConnection.connected);
      expect(transport.savedAddress, original);
      expect(transport.savedIdentity, '0b' * 16);
    },
  );

  for (final loseBindReply in [true, false]) {
    test(
      'OHOS resumes a persisted bind after ${loseBindReply ? 'lost reply' : 'local save failure'}',
      () async {
        final transport = _RecoveryTransport()..failCommit = !loseBindReply;
        addTearDown(transport.close);
        var bound = false;
        var tryingNeighbor = false;
        final ownerPayloadLengths = <int>[];
        transport.onWrite = (link, request) async {
          final address = transport.selectedAddress;
          final type = request.message[2];
          if (address == neighbor && !tryingNeighbor) expect(type, 14);
          switch (type) {
            case 14:
              transport.reply(
                link,
                request,
                0,
                List<int>.filled(16, address == neighbor ? 22 : 11),
              );
            case 3:
              transport.reply(link, request, 0, [
                2,
                1,
                0,
                bound && address != neighbor ? 1 : 0,
                ...List<int>.filled(8, 0),
              ]);
            case 1:
              if (address == neighbor) {
                expect(request.message.length, 26);
                transport.reply(link, request, 2);
                return;
              }
              ownerPayloadLengths.add(request.message.length - 4);
              final firstBind = !bound;
              bound = true;
              if (firstBind && loseBindReply) {
                transport.controller.add((link: link, bytes: null));
              } else {
                transport.reply(link, request, 0);
              }
            case 4:
              transport.reply(link, request, 0);
            case 2:
              transport.reply(link, request, 0, _deviceInfoPayload());
            case 5:
              transport.reply(link, request, 0, _locationPayload());
            case 9:
              transport.reply(link, request, 0, _planPayload());
          }
        };
        final frame = BleFrame(
          transport: transport,
          historyStore: null,
          readPhoneLocation: null,
        );
        addTearDown(frame.dispose);
        await expectLater(
          frame.pairingTransport.pair(
            const PairingCandidate(
              original,
              'ChirpCanvas',
              confirmationCode: '000000',
            ),
          ),
          throwsA(FramePairingFailure.connectionFailed),
        );
        expect(transport.savedAddress, isNull);
        expect(transport.pending.values, [original]);
        tryingNeighbor = true;
        expect(
          await frame.pairingTransport.resumePairing(
            other,
            pageIsCurrent: () => true,
          ),
          isFalse,
        );
        await expectLater(
          frame.pairingTransport.pair(
            const PairingCandidate(
              neighbor,
              'ChirpCanvas',
              confirmationCode: '111111',
            ),
          ),
          throwsA(FramePairingFailure.invalidConfirmationCode),
        );
        tryingNeighbor = false;
        expect(transport.pending.values, [original]);

        expect(
          await frame.pairingTransport.resumePairing(
            const PairingCandidate(replacement, 'ChirpCanvas'),
            pageIsCurrent: () => true,
          ),
          isTrue,
        );
        expect(transport.savedAddress, original);
        expect(ownerPayloadLengths, [22, 16]);
        expect(frame.connection, FrameConnection.connected);

        transport.controller.add((link: transport._activeLink, bytes: null));
        await Future<void>.delayed(Duration.zero);
        transport.nearby = const [
          PairingCandidate(neighbor, 'ChirpCanvas'),
          PairingCandidate(replacement, 'ChirpCanvas'),
        ];
        transport.requests.clear();
        await frame.rediscover();
        expect(transport.remapped, [replacement]);
        expect(transport.savedAddress, original);
        expect(ownerPayloadLengths, [22, 16, 16]);
        expect(transport.requests.map((request) => request.type), [
          14,
          14,
          3,
          1,
          2,
          5,
          9,
          3,
        ]);
      },
    );
  }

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
      var historyAuthorized = true;
      Completer<void>? delayPage;
      final hitLog = SimulatedHitLog(
        generation: BigInt.one,
        blocks: [],
        maxBlocksPerPage: 1,
        isAuthorized: () => historyAuthorized,
      );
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
              if (delayPage case final pending?) await pending.future;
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

        addBlock(4);
        addBlock(5);
        delayPage = Completer<void>();
        await tester.pump(const Duration(seconds: 15));
        expect(pageStarts, [1, 2, 3, 4]);
        frame.setForegroundRefreshActive(false);
        delayPage.complete();
        delayPage = null;
        await tester.pump(const Duration(seconds: 30));
        expect(pageStarts, [1, 2, 3, 4]);
        expect(visibleBlocks(), [3, 2, 1]);

        frame.setForegroundRefreshActive(true);
        await tester.idle();
        expect(pageStarts, [1, 2, 3, 4, 4, 5]);
        expect(visibleBlocks(), [5, 4, 3, 2, 1]);

        historyAuthorized = false;
        await tester.pump(const Duration(seconds: 15));
        expect(frame.connection, FrameConnection.pairingError);
        final requestsAtRevocation = transport.requests.length;
        await tester.pump(const Duration(seconds: 30));
        expect(transport.requests, hasLength(requestsAtRevocation));
        expect(visibleBlocks(), [5, 4, 3, 2, 1]);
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

  testWidgets(
    'Web settings offer explicit re-pairing independent of reconnect',
    (tester) async {
      tester.view.physicalSize = const Size(390, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'accepted_privacy_policy_version': privacyPolicyVersion,
        'first_launch_device_paired': true,
      });
      final preferences = await SharedPreferences.getInstance();
      final transport = _FakeBleTransport(chooser: true, savedAddress: 'old')
        ..onConnect = (_, _) async => throw FramePairingFailure.noRadioDevices;
      addTearDown(transport.close);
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
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(NavigationDestination, '相框设置'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextButton, '重新连接'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '重新配对'));
      await tester.pumpAndSettle();
      expect(find.text('搜索附近相框'), findsOneWidget);
      expect(find.text('扫码'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(transport.savedAddress, 'old');
      expect(transport.connectCalls, hasLength(1));
      expect(transport.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  test(
    'Web re-pairing checks unbound status and switches history only on success',
    () async {
      sqfliteFfiInit();
      final store = await HitLogStore.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      );
      addTearDown(store.close);
      final day = DateTime(2026, 12, 1, 12);
      final old = makeSimulatedBlock(sequence: 1, baseUtc: day, species: 14);
      final fresh = makeSimulatedBlock(sequence: 1, baseUtc: day, species: 23);
      final history = SimulatedHitLog(generation: BigInt.one, blocks: [fresh]);
      await store.commitPage(
        deviceId: 'old',
        generation: BigInt.one,
        blocks: [old],
        expectedCurrentGeneration: null,
        expectedCursor: null,
        cursor: (latestSequence: 1, nextBackfillSequence: 0),
      );
      final transport = _FakeBleTransport(chooser: true, savedAddress: 'old');
      addTearDown(transport.close);
      final restored = Completer<void>();
      transport.onConnect = (address, _) async {
        if (address == 'old') {
          restored.complete();
          throw FramePairingFailure.noRadioDevices;
        }
        return ++transport._nextLink;
      };
      final frame = BleFrame(
        transport: transport,
        historyStore: store,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await restored.future;
      await Future<void>.delayed(Duration.zero);
      final originalLog = frame.log;
      final pairing = frame.pairingTransport;
      const candidate = PairingCandidate('new', 'ChirpCanvas');
      var bound = true;
      var timeValid = true;
      transport.onWrite = (link, request) async {
        switch (request.message[2]) {
          case 3:
            transport.reply(
              link,
              request,
              0,
              _statusPayload()
                ..[1] = timeValid ? 1 : 0
                ..[3] = bound ? 1 : 0,
            );
          case 1:
            if (bound) {
              expect(request.message.skip(4), transport.ownerBytes);
              transport.reply(link, request, 0);
              return;
            }
            expect(request.message.length, 26);
            bound = String.fromCharCodes(request.message.skip(20)) == '123456';
            if (bound) throw StateError('lost Bind reply');
            transport.reply(link, request, bound ? 0 : 2);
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
          case 12:
          case 13:
            final response = HitLogWire.decodeMessage(
              await history.exchange(request.message),
            );
            transport.reply(
              link,
              request,
              response.status.wireCode,
              response.body,
            );
        }
      };
      Future<bool> check() =>
          pairing.resumePairing(candidate, pageIsCurrent: () => true);
      Future<void> submit(String code) => pairing.pair(
        PairingCandidate(candidate.id, candidate.name, confirmationCode: code),
      );
      await expectLater(
        check(),
        throwsA(FramePairingFailure.browserFrameStillBound),
      );
      bound = false;
      expect(await check(), isFalse);
      // The board may be bound by another client while the dialog is open.
      bound = true;
      await expectLater(
        submit('123456'),
        throwsA(FramePairingFailure.browserFrameStillBound),
      );
      expect(transport.requests.map((r) => r.type), [3, 3, 3]);
      bound = false;
      await expectLater(
        submit('000000'),
        throwsA(FramePairingFailure.invalidConfirmationCode),
      );
      expect(transport.pendingDevice, isNull);
      timeValid = false;
      await expectLater(
        submit('123456'),
        throwsA(FramePairingFailure.connectionFailed),
      );
      expect(transport.savedAddress, 'old');
      expect(frame.log, same(originalLog));
      expect(frame.isConnected, isFalse);
      expect(bound, isTrue);
      await expectLater(
        pairing.resumePairing(
          const PairingCandidate('other', 'ChirpCanvas'),
          pageIsCurrent: () => true,
        ),
        throwsA(FramePairingFailure.browserFrameStillBound),
      );
      expect(transport.pendingDevice, 'new');
      await expectLater(check(), throwsA(FramePairingFailure.connectionFailed));
      expect(transport.savedAddress, 'old');
      expect(frame.log, same(originalLog));
      timeValid = true;
      expect(await check(), isTrue);
      expect(transport.pendingDevice, isNull);
      expect(frame.isConnected, isTrue);
      expect(transport.savedAddress, 'new');
      await frame.syncHistory();
      expect((await store.readLog('old')).blocks.single.block.bytes, old.bytes);
      expect(
        (await store.readLog('new')).blocks.single.block.bytes,
        fresh.bytes,
      );
    },
  );

  test(
    'Web re-pairing commits on successful storage even if GATT closes during save',
    () async {
      sqfliteFfiInit();
      final store = await HitLogStore.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      );
      addTearDown(store.close);
      final day = DateTime(2026, 12, 1, 12);
      for (final (id, species) in [('old', 14), ('new', 23)]) {
        await store.commitPage(
          deviceId: id,
          generation: BigInt.one,
          blocks: [
            makeSimulatedBlock(sequence: 1, baseUtc: day, species: species),
          ],
          expectedCurrentGeneration: null,
          expectedCursor: null,
          cursor: (latestSequence: 1, nextBackfillSequence: 0),
        );
      }
      final transport = _FakeBleTransport(chooser: true, savedAddress: 'old');
      addTearDown(transport.close);
      final restored = Completer<void>();
      transport.onConnect = (_, _) async {
        restored.complete();
        throw FramePairingFailure.noRadioDevices;
      };
      final frame = BleFrame(
        transport: transport,
        historyStore: store,
        readPhoneLocation: null,
      );
      addTearDown(frame.dispose);
      await restored.future;
      await Future<void>.delayed(Duration.zero);
      transport.onConnect = null;
      final oldLog = frame.log;
      var bindStatus = 3;
      var bound = false;
      transport.onWrite = (link, request) async {
        if (request.message[2] == 1) {
          bound = bindStatus == 0;
          transport.reply(link, request, bindStatus);
          return;
        }
        final payload = switch (request.message[2]) {
          3 => _statusPayload()..[3] = bound ? 1 : 0,
          4 => <int>[],
          2 => _deviceInfoPayload(supportsHistory: true),
          5 => _locationPayload(),
          9 => _planPayload(),
          _ => fail('Unexpected request'),
        };
        transport.reply(link, request, 0, payload);
      };
      const device = PairingCandidate(
        'new',
        'ChirpCanvas',
        confirmationCode: '123456',
      );
      final pairing = frame.pairingTransport;
      expect(
        await pairing.resumePairing(device, pageIsCurrent: () => true),
        isFalse,
      );
      await expectLater(
        pairing.pair(device),
        throwsA(FramePairingFailure.boundElsewhere),
      );
      expect(transport.requests.map((r) => r.type), [3, 3, 1]);
      expect(transport.pendingDevice, isNull);
      expect(frame.connection, FrameConnection.disconnected);
      expect(transport.savedAddress, 'old');
      expect(frame.log, same(oldLog));

      bindStatus = 0;
      transport.beforeRememberAddress = () async =>
          throw StateError('storage full');
      await expectLater(
        pairing.pair(device),
        throwsA(FramePairingFailure.connectionFailed),
      );
      expect(frame.connection, FrameConnection.disconnected);
      expect(transport.savedAddress, 'old');
      expect(frame.log, same(oldLog));

      expect(bound, isTrue);
      final newHistory = Completer<void>();
      final published = <FrameConnection>[];
      frame.addListener(() {
        published.add(frame.connection);
        if (!newHistory.isCompleted &&
            frame.log.firstBySpecies.keys.any(
              (bird) => bird.deploymentIndex == 23,
            )) {
          newHistory.complete();
        }
      });
      transport.beforeRememberAddress = () async {
        transport.controller.add((link: transport._activeLink, bytes: null));
        await Future<void>.delayed(Duration.zero);
        expect(transport.savedAddress, 'old');
        expect(frame.log, same(oldLog));
      };
      await pairing.pair(device);
      expect(transport.savedAddress, 'new');
      expect(frame.connection, FrameConnection.disconnected);
      expect(frame.canSyncHistory, isFalse);
      await frame.syncHistory();
      await newHistory.future.timeout(const Duration(seconds: 2));
      expect(published, everyElement(FrameConnection.disconnected));
      expect(
        frame.log.firstBySpecies.keys.map((bird) => bird.deploymentIndex),
        isNot(contains(14)),
      );
      expect(
        transport.requests.map((r) => r.type),
        isNot(anyElement(isIn([12, 13]))),
      );
      await frame.reconnect();
      expect(transport.connectCalls.last.address, 'new');
      expect(frame.canSyncHistory, isTrue);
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
