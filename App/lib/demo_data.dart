import 'dart:async';

import 'package:flutter/foundation.dart';

import 'bird_catalog.dart';
import 'detection.dart';
import 'frame_controller.dart';
import 'frame_dates.dart';
import 'frame_location.dart';
import 'frame_pairing.dart';
import 'hit_log_projection.dart';
import 'hit_log_sync.dart';
import 'web_bluetooth.dart';

/// 在没有连板时提供可操作的相框状态与固定历史样例。
class DemoFrame extends FrameController {
  DemoFrame({HitLogSynchronizer? historySync, bool historyUnavailable = false})
    : _historySync = historySync,
      _historyUnavailable = historyUnavailable;

  final HitLogSynchronizer? _historySync;
  final bool _historyUnavailable;
  int _connectionRevision = 0;
  Future<void>? _hitSyncInProgress;

  @override
  late final pairingTransport = DemoFramePairingTransport(
    onPaired: () {
      if (!_disposed) connect();
    },
  );
  bool _disposed = false;

  static const demoName = '窗边相框';
  static const demoFirmwareVersion = '0.1.0-demo';
  static const pairingCode = '0725';

  // Anchor the fixture once so existing records keep their dates across midnight.
  static final _sampleDay = localToday;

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

  @override
  FrameConnection connection = FrameConnection.connected;
  @override
  FrameLocation? location;
  DateTime? lastTimeSyncedAt = DateTime.now();
  bool _syncInterrupted = false;
  @override
  late DetectionLog log = _hasDemoSummaries
      ? DetectionLog(_availableSamples())
      : DetectionLog.empty;

  @override
  String get name => demoName;
  @override
  String get firmwareVersion => demoFirmwareVersion;
  Timer? _syncTimer;
  Completer<void>? _syncCompletion;
  late DateTime? _lastSyncedAt = _hasDemoSummaries ? DateTime.now() : null;
  late List<RecognitionWindow> _recognitionWindows = const [];
  late RecognitionScheduleMode _recognitionScheduleMode =
      RecognitionScheduleMode.pauseWithin;
  late bool _recognitionStopped = false;

  @override
  bool get isSyncing => _syncTimer != null || _hitSyncInProgress != null;
  @override
  bool get canSyncHistory => isConnected && !_historyUnavailable;
  bool get _hasDemoSummaries => _historySync == null && !_historyUnavailable;

  @override
  List<RecognitionWindow> get recognitionWindows => _recognitionWindows;
  @override
  RecognitionScheduleMode get recognitionScheduleMode =>
      _recognitionScheduleMode;
  @override
  bool get recognitionStopped => _recognitionStopped;

  @override
  String recognitionLabel(DateTime now) {
    if (!isConnected) return '状态未知';
    if (_recognitionStopped) return '识别已停止';
    return _recognitionScheduledAtMinute(now.hour * 60 + now.minute)
        ? '正在识别'
        : '识别已暂停';
  }

  bool _recognitionScheduledAtMinute(int minute) {
    final inWindow = _recognitionWindows.any(
      (window) => window.containsMinute(minute),
    );
    return switch (_recognitionScheduleMode) {
      RecognitionScheduleMode.recognizeWithin => inWindow,
      RecognitionScheduleMode.pauseWithin => !inWindow,
    };
  }

  /// Active spans of the daily plan, measured in minutes from midnight.
  @override
  Iterable<({int start, int end})> get recognitionCoverage sync* {
    const endOfDay = Duration.minutesPerDay;
    final boundaries = {
      0,
      endOfDay,
      for (final window in _recognitionWindows) ...[
        window.startMinute,
        window.endMinute,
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

  @override
  void setRecognitionSchedule(Iterable<RecognitionWindow> windows) {
    if (!isConnected) return;
    _recognitionWindows = List.unmodifiable(
      windows.where((window) => window.start != window.end),
    );
    notifyListeners();
  }

  @override
  void setRecognitionScheduleMode(RecognitionScheduleMode mode) {
    if (!isConnected || mode == _recognitionScheduleMode) return;
    _recognitionScheduleMode = mode;
    notifyListeners();
  }

  @override
  void setRecognitionStopped(bool stopped) {
    if (!isConnected || stopped == _recognitionStopped) return;
    _recognitionStopped = stopped;
    notifyListeners();
  }

  @override
  String syncLabel(DateTime now) {
    if (_historyUnavailable) return '本地记录不可用';
    if (isSyncing) return '同步中';
    if (_syncInterrupted) return '同步未完成';
    final last = _lastSyncedAt;
    if (last == null) return '待同步';
    final minutes = now.difference(last).inMinutes;
    return minutes <= 0 ? '刚刚' : '$minutes分钟前';
  }

  @override
  Future<void> reconnect() async => connect();

  void connect() {
    _connectionRevision++;
    if (connection == FrameConnection.unpaired && _hasDemoSummaries) {
      log = DetectionLog(_availableSamples());
      _lastSyncedAt = DateTime.now();
    }
    // The demo acknowledges the time write immediately on each connection.
    connection = FrameConnection.connected;
    lastTimeSyncedAt = DateTime.now();
    notifyListeners();
  }

  void disconnect({bool pairingRejected = false}) {
    _connectionRevision++;
    _syncInterrupted = _syncInterrupted || isSyncing;
    _cancelSync();
    connection = pairingRejected
        ? FrameConnection.pairingError
        : FrameConnection.disconnected;
    notifyListeners();
  }

  @override
  Future<void> syncHistory() async {
    if (!canSyncHistory) return;
    if (_historySync case final historySync?) {
      if (_hitSyncInProgress case final pending?) return pending;
      _syncInterrupted = false;
      final pending = _hitSyncInProgress = _syncHitLog(
        historySync,
        _connectionRevision,
      );
      notifyListeners();
      return pending;
    }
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

  /// 启动时先读本地历史，断开状态下也能浏览；用户同步时再联系相框。
  Future<void> restoreHitLog() async {
    final historySync = _historySync;
    if (historySync == null || _disposed) return;
    try {
      final stored = await historySync.store.readLog(historySync.deviceId);
      if (_disposed) return;
      log = projectHitLog(stored);
      notifyListeners();
    } catch (error) {
      _syncInterrupted = true;
      if (!_disposed) notifyListeners();
      debugPrint('读取本地识别记录失败: $error');
    }
  }

  Future<void> _syncHitLog(HitLogSynchronizer sync, int revision) async {
    BigInt? publishedGeneration;
    bool sessionIsCurrent() =>
        !_disposed && isConnected && revision == _connectionRevision;
    try {
      await sync.sync(
        sessionIsCurrent: sessionIsCurrent,
        onPageCommitted: (generation) async {
          // 首次或刚切换世代时，第一整页可见。剩余页一起刷新，避免反复重算历史。
          if (publishedGeneration == generation) return;
          publishedGeneration = generation;
          await restoreHitLog();
        },
      );
      if (sessionIsCurrent()) _lastSyncedAt = DateTime.now();
    } catch (error) {
      _syncInterrupted = true;
      debugPrint('识别记录同步未完成: $error');
    } finally {
      await restoreHitLog();
      _hitSyncInProgress = null;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void setLocation(FrameLocation? value) {
    if (!isConnected || location == value) return;
    location = value;
    notifyListeners();
  }

  void preview({required bool paired, FrameLocation? savedLocation}) {
    _connectionRevision++;
    _cancelSync();
    connection = paired ? FrameConnection.connected : FrameConnection.unpaired;
    location = paired ? savedLocation : null;
    lastTimeSyncedAt = paired ? DateTime.now() : null;
    _syncInterrupted = false;
    if (_hasDemoSummaries) {
      log = paired ? DetectionLog(_availableSamples()) : DetectionLog.empty;
      _lastSyncedAt = paired ? DateTime.now() : null;
    }
    if (!paired) {
      _recognitionWindows = const [];
      _recognitionScheduleMode = RecognitionScheduleMode.pauseWithin;
      _recognitionStopped = false;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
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

class DemoFramePairingTransport extends FramePairingTransport {
  const DemoFramePairingTransport({this.onPaired});

  final VoidCallback? onPaired;

  @override
  bool get scanRequiresUserGesture => kIsWeb;

  @override
  List<PairingCandidate> get initialCandidates =>
      kIsWeb ? const [candidate] : const [];

  @override
  Future<String?> Function()? get previewBrowserChooser =>
      kIsWeb ? selectBrowserFrame : null;

  static const candidate = PairingCandidate(
    'demo-frame',
    DemoFrame.demoName,
    subtitle: '演示相框',
  );

  @override
  Future<List<PairingCandidate>> scan() async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
    return const [candidate];
  }

  @override
  PairingCandidate? fromCode(String value) =>
      value == DemoFrame.pairingCode ? candidate : null;

  @override
  Future<void> pair(PairingCandidate candidate) async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (candidate.id != DemoFramePairingTransport.candidate.id) {
      throw FramePairingFailure.connectionFailed;
    }
    onPaired?.call();
  }
}
