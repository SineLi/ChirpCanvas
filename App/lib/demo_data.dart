import 'dart:async';

import 'package:flutter/material.dart';

import 'bird_catalog.dart';

import 'detection.dart';
import 'frame_location.dart';

enum DemoConnection {
  connected('已连接', Icons.bluetooth_connected_rounded),
  disconnected('未连接', Icons.bluetooth_disabled_rounded),
  pairingError('连接异常', Icons.error_outline_rounded),
  unpaired('未配对', Icons.bluetooth_searching_rounded);

  const DemoConnection(this.label, this.icon);

  final String label;
  final IconData icon;
}

enum RecognitionScheduleMode {
  recognizeWithin('时段内识别'),
  pauseWithin('时段内暂停');

  const RecognitionScheduleMode(this.label);
  final String label;
}

class RecognitionWindow {
  const RecognitionWindow(this.start, this.end);

  final TimeOfDay start;
  final TimeOfDay end;

  int get _startMinute => start.hour * 60 + start.minute;
  int get _endMinute => end.hour * 60 + end.minute;

  bool get crossesMidnight => _startMinute > _endMinute;

  bool _containsMinute(int minute) => crossesMidnight
      ? minute >= _startMinute || minute < _endMinute
      : minute >= _startMinute && minute < _endMinute;

  @override
  bool operator ==(Object other) =>
      other is RecognitionWindow && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);
}

/// In-memory stand-in for pairing, location sync, and the frame's record history.
class DemoFrame extends ChangeNotifier {
  static const demoName = '窗边相框';
  static const demoFirmwareVersion = '0.1.0-demo';
  static const pairingCode = '0725';
  static DateTime get referenceDay => DateUtils.dateOnly(DateTime.now());

  // Anchor the fixture once so existing records keep their dates across midnight.
  static final _sampleDay = referenceDay;

  // Match the history reader's newest-first order. Later events become available
  // as the demo clock advances and a sync reads the fixture again.
  static const _events = [
    (0, 18, 34, 211),
    (0, 16, 58, 212),
    (0, 16, 44, 14),
    (0, 16, 12, 255),
    (0, 15, 53, 212),
    (0, 13, 36, 255),
    (0, 12, 28, 14),
    (0, 12, 17, 211),
    (0, 10, 48, 212),
    (0, 10, 41, 255),
    (0, 9, 26, 211),
    (0, 8, 4, 255),
    (0, 7, 49, 212),
    (0, 7, 23, 212),
    (0, 7, 16, 211),
    (0, 7, 8, 255),
    (0, 7, 2, 212),
    (0, 6, 54, 14),
    (0, 6, 48, 255),
    (0, 6, 21, 212),
    (0, 5, 58, 211),
    (-1, 17, 12, 212),
    (-1, 8, 37, 255),
    (-1, 7, 41, 211),
    (-3, 8, 16, 211),
    (-9, 7, 45, 212),
  ];

  static final _samples = [
    for (final (index, (day, hour, minute, species)) in _events.indexed)
      Detection(
        eventSeq: _events.length - index,
        bird: deploymentSpecies[species],
        time: DateTime(
          _sampleDay.year,
          _sampleDay.month,
          _sampleDay.day + day,
          hour,
          minute,
        ),
      ),
  ];
  static List<Detection> _availableSamples() {
    final now = DateTime.now();
    return List.unmodifiable(
      _samples.where((entry) => !entry.time.isAfter(now)),
    );
  }

  DemoConnection connection = DemoConnection.connected;
  FrameLocation? location;
  DateTime? lastTimeSyncedAt = DateTime.now();
  bool _syncInterrupted = false;
  DetectionLog log = DetectionLog(_availableSamples());

  String get name => demoName;
  String get firmwareVersion => demoFirmwareVersion;
  Timer? _syncTimer;
  Completer<void>? _syncCompletion;
  DateTime? _lastSyncedAt = DateTime.now();
  late List<RecognitionWindow> _recognitionWindows = const [];
  late RecognitionScheduleMode _recognitionScheduleMode =
      RecognitionScheduleMode.pauseWithin;
  late bool _recognitionStopped = false;

  bool get isConnected => connection == DemoConnection.connected;
  bool get isSyncing => _syncTimer != null;

  List<RecognitionWindow> get recognitionWindows => _recognitionWindows;
  RecognitionScheduleMode get recognitionScheduleMode =>
      _recognitionScheduleMode;
  bool get recognitionStopped => _recognitionStopped;

  String recognitionLabel(DateTime now) {
    if (!isConnected) return '状态未知';
    if (_recognitionStopped) return '识别已停止';
    return _recognitionScheduledAtMinute(now.hour * 60 + now.minute)
        ? '正在识别'
        : '识别已暂停';
  }

  bool _recognitionScheduledAtMinute(int minute) {
    final inWindow = _recognitionWindows.any(
      (window) => window._containsMinute(minute),
    );
    return switch (_recognitionScheduleMode) {
      RecognitionScheduleMode.recognizeWithin => inWindow,
      RecognitionScheduleMode.pauseWithin => !inWindow,
    };
  }

  /// Active spans of the daily plan, measured in minutes from midnight.
  Iterable<({int start, int end})> get recognitionCoverage sync* {
    const endOfDay = Duration.minutesPerDay;
    final boundaries = {
      0,
      endOfDay,
      for (final window in _recognitionWindows) ...[
        window._startMinute,
        window._endMinute,
      ],
    }.toList()..sort();
    int? activeStart;
    for (final minute in boundaries) {
      if (minute < endOfDay && _recognitionScheduledAtMinute(minute)) {
        activeStart ??= minute;
      } else if (activeStart != null) {
        yield (start: activeStart, end: minute);
        activeStart = null;
      }
    }
  }

  void setRecognitionSchedule(Iterable<RecognitionWindow> windows) {
    if (!isConnected) return;
    _recognitionWindows = List.unmodifiable(
      windows.where((window) => window.start != window.end),
    );
    notifyListeners();
  }

  void setRecognitionScheduleMode(RecognitionScheduleMode mode) {
    if (!isConnected || mode == _recognitionScheduleMode) return;
    _recognitionScheduleMode = mode;
    notifyListeners();
  }

  void setRecognitionStopped(bool stopped) {
    if (!isConnected || stopped == _recognitionStopped) return;
    _recognitionStopped = stopped;
    notifyListeners();
  }

  String syncLabel(DateTime now) {
    if (isSyncing) return '同步中';
    if (_syncInterrupted) return '同步未完成';
    final last = _lastSyncedAt;
    if (last == null) return '待同步';
    final minutes = now.difference(last).inMinutes;
    return minutes <= 0 ? '刚刚' : '$minutes分钟前';
  }

  void connect() {
    if (connection == DemoConnection.unpaired) {
      log = DetectionLog(_availableSamples());
      _lastSyncedAt = DateTime.now();
    }
    // The demo acknowledges the time write immediately on each connection.
    connection = DemoConnection.connected;
    lastTimeSyncedAt = DateTime.now();
    notifyListeners();
  }

  void disconnect({bool pairingRejected = false}) {
    _syncInterrupted = _syncInterrupted || isSyncing;
    _cancelSync();
    connection = pairingRejected
        ? DemoConnection.pairingError
        : DemoConnection.disconnected;
    notifyListeners();
  }

  Future<void> syncHistory() async {
    if (!isConnected) return;
    if (_syncCompletion case final pending?) return pending.future;
    _syncInterrupted = false;
    final completion = _syncCompletion = Completer<void>();
    _syncTimer = Timer(const Duration(milliseconds: 450), () {
      log = DetectionLog(_availableSamples());
      _lastSyncedAt = DateTime.now();
      _cancelSync();
      notifyListeners();
    });
    notifyListeners();
    return completion.future;
  }

  void setLocation(FrameLocation? value) {
    if (!isConnected || location == value) return;
    location = value;
    notifyListeners();
  }

  void preview({required bool paired, FrameLocation? savedLocation}) {
    _cancelSync();
    connection = paired ? DemoConnection.connected : DemoConnection.unpaired;
    location = paired ? savedLocation : null;
    lastTimeSyncedAt = paired ? DateTime.now() : null;
    _syncInterrupted = false;
    log = paired ? DetectionLog(_availableSamples()) : DetectionLog.empty;
    _lastSyncedAt = paired ? DateTime.now() : null;
    if (!paired) {
      _recognitionWindows = const [];
      _recognitionScheduleMode = RecognitionScheduleMode.pauseWithin;
      _recognitionStopped = false;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _cancelSync();
    super.dispose();
  }

  void _cancelSync() {
    _syncTimer?.cancel();
    _syncTimer = null;
    _syncCompletion?.complete();
    _syncCompletion = null;
  }
}

String formatTime(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String formatDate(DateTime time) => '${time.month}月${time.day}日';

String formatHour(int hour) => '${hour.toString().padLeft(2, '0')}:00';

String formatHourRange(int hour) =>
    '${formatHour(hour)}–${formatHour(hour + hourBandSize)}';

const hourBandSize = 2;

int hourBandStart(int hour) => hour - hour % hourBandSize;
