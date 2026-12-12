import 'dart:async';

import 'package:flutter/material.dart';

import 'detection.dart';
import 'frame_location.dart';
import 'frame_pairing.dart';

enum FrameConnection {
  connected('已连接', Icons.bluetooth_connected_rounded),
  disconnected('未连接', Icons.bluetooth_disabled_rounded),
  pairingError('连接异常', Icons.error_outline_rounded),
  unpaired('未配对', Icons.bluetooth_searching_rounded);

  const FrameConnection(this.label, this.icon);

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

  int get startMinute => start.hour * 60 + start.minute;
  int get endMinute => end.hour * 60 + end.minute;

  bool get crossesMidnight => startMinute > endMinute;

  bool containsMinute(int minute) => crossesMidnight
      ? minute >= startMinute || minute < endMinute
      : minute >= startMinute && minute < endMinute;

  @override
  bool operator ==(Object other) =>
      other is RecognitionWindow && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);
}

enum DeviceRecognition {
  running('正在识别'),
  paused('识别已暂停'),
  stopped('识别已停止'),
  unavailable('状态未知');

  const DeviceRecognition(this.label);
  final String label;
}

class FramePosition {
  const FramePosition(this.location, this.utcOffset);

  final FrameLocation? location;
  final Duration? utcOffset;
}

enum FrameWriteFailure implements Exception {
  invalidLocation('设备拒绝了位置或时区偏移。'),
  invalidPlan('设备拒绝了识别计划。请检查时段是否重复。'),
  planTooLong('已达到相框支持的时段数量。'),
  persistenceFailed('相框未保存改动，请重试。');

  const FrameWriteFailure(this.message);
  final String message;
}

/// 开关、模式和所有时段一起提交。时段包含起点，跨午夜时从天末接到次日。
class RecognitionPlan {
  RecognitionPlan({
    this.enabled = true,
    this.mode = RecognitionScheduleMode.pauseWithin,
    Iterable<RecognitionWindow> windows = const [],
  }) : windows = List.unmodifiable(windows);

  final bool enabled;
  final RecognitionScheduleMode mode;
  final List<RecognitionWindow> windows;

  RecognitionPlan copyWith({
    bool? enabled,
    RecognitionScheduleMode? mode,
    Iterable<RecognitionWindow>? windows,
  }) => RecognitionPlan(
    enabled: enabled ?? this.enabled,
    mode: mode ?? this.mode,
    windows: windows ?? this.windows,
  );

  bool includesMinute(int minute) {
    final inWindow = windows.any((window) => window.containsMinute(minute));
    return mode == RecognitionScheduleMode.recognizeWithin
        ? inWindow
        : !inWindow;
  }

  /// 24 小时图示用时段并集，设备实际识别状态另行读回。
  Iterable<({int start, int end})> get coverage sync* {
    const endOfDay = Duration.minutesPerDay;
    final boundaries = {
      0,
      endOfDay,
      for (final window in windows) ...[window.startMinute, window.endMinute],
    }.toList()..sort();
    int? activeStart;
    for (final minute in boundaries) {
      if (minute < endOfDay && includesMinute(minute)) {
        activeStart ??= minute;
      } else if (activeStart != null) {
        yield (start: activeStart, end: minute);
        activeStart = null;
      }
    }
  }
}

/// 首次引导、首页、记录与设置都使用同一份相框状态。App 持有实例，页面只读取状态或发起操作。
abstract class FrameController extends ChangeNotifier {
  FramePairingTransport get pairingTransport;
  FrameConnection get connection;
  bool get isConnected => connection == FrameConnection.connected;
  String get name;
  String get firmwareVersion;
  FrameLocation? get location;
  ReadPhoneLocation? get readPhoneLocation => null;
  Duration? get fixedUtcOffset => location?.utcOffset;
  DetectionLog get log;
  bool get isSyncing;
  bool get canSyncHistory => isConnected;
  bool get canClearLocalHistory;
  String syncLabel(DateTime now);

  /// 扫码和搜索在 pairingTransport 中完成绑定。此方法用于已配对相框的普通重连。
  Future<void> reconnect();
  bool get canRediscover => false;
  Future<void> rediscover() => reconnect();
  Future<void> cancelRediscovery() async {}

  /// 首页下拉刷新和设置页手动同步都走这里。断开后仍可读取已缓存的记录。
  Future<void> syncHistory();

  /// Clear records stored in the app, including those from previous frames.
  Future<void> clearLocalHistory();

  FutureOr<void> setLocation(FrameLocation? value);
  List<RecognitionWindow> get recognitionWindows;
  RecognitionScheduleMode get recognitionScheduleMode;
  bool get recognitionStopped;
  String get recognitionLabel;
  int? get recognitionWindowLimit => null;
  Iterable<({int start, int end})> get recognitionCoverage;
  FutureOr<void> setRecognitionSchedule(Iterable<RecognitionWindow> windows);
  FutureOr<void> setRecognitionScheduleMode(RecognitionScheduleMode mode);
  FutureOr<void> setRecognitionStopped(bool stopped);
}
