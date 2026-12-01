import 'package:chirpcanvas/demo_data.dart';
import 'package:chirpcanvas/frame_controller.dart';
import 'package:chirpcanvas/frame_location.dart';
import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/simulated_frame_device.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _crossMidnight = RecognitionWindow(
  TimeOfDay(hour: 22, minute: 0),
  TimeOfDay(hour: 6, minute: 0),
);
const _day = RecognitionWindow(
  TimeOfDay(hour: 12, minute: 0),
  TimeOfDay(hour: 13, minute: 0),
);

void main() {
  test(
    'one owner binds via QR/search, reconnects, and must reset to change owner',
    () async {
      final device = SimulatedFrameDevice(
        name: 'Read back',
        firmwareVersion: 'fixture',
      );
      final initialOwner = DemoFrame(device: device, clientId: 'first');
      final nextOwner = DemoFrame(device: device, clientId: 'second');
      addTearDown(initialOwner.dispose);
      addTearDown(nextOwner.dispose);
      expect(initialOwner.connection, FrameConnection.unpaired);
      expect(initialOwner.lastTimeSyncedAt, isNull);
      expect(
        () => initialOwner.setLocation(null),
        throwsA(FramePairingFailure.authorizationFailed),
      );
      final scanned = (await initialOwner.pairingTransport.scan()).single;
      final qr = initialOwner.pairingTransport.fromCode(DemoFrame.pairingCode)!;
      expect(qr.id, scanned.id);

      final results = await Future.wait([
        for (final (frame, candidate) in [
          (initialOwner, qr),
          (nextOwner, scanned),
        ])
          frame.pairingTransport
              .pair(candidate)
              .then<FramePairingFailure?>(
                (_) => null,
                onError: (Object error) => error as FramePairingFailure,
              ),
      ]);
      final first = results.first == null ? initialOwner : nextOwner;
      final second = identical(first, initialOwner) ? nextOwner : initialOwner;
      expect(
        results,
        unorderedEquals([null, FramePairingFailure.boundElsewhere]),
      );
      expect(first.name, 'Read back');
      expect(first.firmwareVersion, 'fixture');
      device.restart();
      expect(first.connection, FrameConnection.disconnected);
      await first.reconnect();
      expect(first.connection, FrameConnection.connected);
      first.setLocation(FrameLocation.defaultDemoLocation);
      first.setRecognitionSchedule([_crossMidnight]);

      device.resetBinding();
      await expectLater(
        first.reconnect(),
        throwsA(FramePairingFailure.authorizationFailed),
      );
      expect(first.connection, FrameConnection.pairingError);
      await second.pairingTransport.pair(scanned);
      expect(second.location, FrameLocation.defaultDemoLocation);
      expect(second.recognitionWindows, [_crossMidnight]);
    },
  );

  test(
    'UTC acknowledgement is independent of location and clearing retains fixed offset',
    () async {
      final device = SimulatedFrameDevice()..acceptClockWrites = false;
      final utc = DateTime.utc(2026, 1, 1, 14);
      final frame = DemoFrame(device: device, utcNow: utc.toLocal);
      addTearDown(frame.dispose);

      frame.connect();
      expect(frame.isConnected, isTrue);
      expect(frame.lastTimeSyncedAt, isNull);
      expect(frame.recognitionLabel, '识别已暂停');

      device.acceptClockWrites = true;
      frame.disconnect();
      await frame.reconnect();
      expect(frame.lastTimeSyncedAt, utc);
      expect(frame.lastTimeSyncedAt!.isUtc, isTrue);
      expect(frame.location, isNull);
      frame.setLocation(FrameLocation.defaultDemoLocation);
      expect(frame.fixedUtcOffset, const Duration(hours: 8));
      device.acceptConfigWrites = false;
      expect(
        () => frame.setLocation(null),
        throwsA(FrameWriteFailure.persistenceFailed),
      );
      expect(frame.location, FrameLocation.defaultDemoLocation);

      device.acceptConfigWrites = true;
      frame.setLocation(null);
      frame.disconnect();
      await frame.reconnect();
      expect(frame.location, isNull);
      expect(frame.fixedUtcOffset, const Duration(hours: 8));
    },
  );

  test(
    'whole-plan acknowledgement and actual device state at midnight and failure',
    () {
      var elapsed = Duration.zero;
      final device = SimulatedFrameDevice(
        planWindowLimit: 1,
        monotonicTime: () => elapsed,
      );
      final frame = DemoFrame(
        device: device,
        utcNow: () => DateTime.utc(2026, 1, 1, 14, 59),
      );
      addTearDown(frame.dispose);
      frame.connect();
      frame.setLocation(FrameLocation.defaultDemoLocation);
      frame.setRecognitionScheduleMode(RecognitionScheduleMode.recognizeWithin);
      expect(frame.recognitionLabel, '识别已暂停');
      frame.setRecognitionSchedule([_crossMidnight]);
      expect(frame.recognitionLabel, '正在识别');
      elapsed = const Duration(hours: 7, minutes: 1);
      expect(frame.recognitionLabel, '识别已暂停');

      expect(
        () => frame.setRecognitionSchedule([_crossMidnight, _day]),
        throwsA(FrameWriteFailure.planTooLong),
      );
      expect(frame.recognitionWindows, [_crossMidnight]);
      device.acceptConfigWrites = false;
      expect(
        () => frame.setRecognitionStopped(true),
        throwsA(FrameWriteFailure.persistenceFailed),
      );
      expect(frame.recognitionStopped, isFalse);
      expect(
        frame.recognitionScheduleMode,
        RecognitionScheduleMode.recognizeWithin,
      );
      device.acceptConfigWrites = true;
      frame.setRecognitionStopped(true);
      expect(frame.recognitionLabel, '识别已停止');
      device.recognitionReady = false;
      expect(frame.recognitionLabel, '状态未知');
      frame.disconnect();
      expect(frame.recognitionLabel, '状态未知');
    },
  );
}
