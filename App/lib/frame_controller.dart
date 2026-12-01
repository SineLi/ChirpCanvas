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

/// 首次引导、首页、记录与设置都使用同一份相框状态。App 持有实例，页面只读取状态或发起操作。
abstract class FrameController extends ChangeNotifier {
  FramePairingTransport get pairingTransport;
  FrameConnection get connection;
  bool get isConnected => connection == FrameConnection.connected;
  String get name;
  String get firmwareVersion;
  FrameLocation? get location;
  DetectionLog get log;
  bool get isSyncing;
  bool get canSyncHistory => isConnected;
  String syncLabel(DateTime now);

  /// 扫码和搜索在 pairingTransport 中完成绑定。此方法用于已配对相框的普通重连。
  Future<void> reconnect();

  /// 首页下拉刷新和设置页手动同步都走这里。断开后仍可读取已缓存的记录。
  Future<void> syncHistory();

  void setLocation(FrameLocation? value);
  List<RecognitionWindow> get recognitionWindows;
  RecognitionScheduleMode get recognitionScheduleMode;
  bool get recognitionStopped;
  String recognitionLabel(DateTime now);
  Iterable<({int start, int end})> get recognitionCoverage;
  void setRecognitionSchedule(Iterable<RecognitionWindow> windows);
  void setRecognitionScheduleMode(RecognitionScheduleMode mode);
  void setRecognitionStopped(bool stopped);
}
