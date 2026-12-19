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
import 'simulated_frame_device.dart';
import 'web_bluetooth.dart';

/// 在没有连板时提供可操作的模拟相框与历史。
class DemoFrame extends FrameController {
  DemoFrame({
    HitLogSynchronizer? historySync,
    bool historyUnavailable = false,
    SimulatedFrameDevice? device,
    String clientId = 'demo-client',
    DateTime Function()? utcNow,
    bool previewBrowserChooser = false,
    this.readPhoneLocation,
    this.requestBluetoothPermission,
  }) : _historySync = historySync,
       _historyUnavailable = historyUnavailable,
       _device = device ?? SimulatedFrameDevice(),
       _clientId = clientId,
       _previewBrowserChooser = previewBrowserChooser,
       _utcNow = utcNow ?? DateTime.now {
    if (device == null) connect();
  }

  @override
  final ReadPhoneLocation? readPhoneLocation;
  final Future<void> Function()? requestBluetoothPermission;
  final SimulatedFrameDevice _device;
  final String _clientId;
  final bool _previewBrowserChooser;
  final DateTime Function() _utcNow;
  Object? _session;
  FrameConnection _connection = FrameConnection.unpaired;
  FramePosition _position = const FramePosition(null, null);
  RecognitionPlan _plan = RecognitionPlan();
  final HitLogSynchronizer? _historySync;
  final bool _historyUnavailable;
  int _connectionRevision = 0;
  Future<void>? _hitSyncInProgress;
  bool _clearingLocalHistory = false;
  int _localHistoryRevision = 0;
  DateTime? _samplesClearedAt;

  @override
  late final pairingTransport = DemoFramePairingTransport(
    showBrowserChooser: _previewBrowserChooser,
    requestBluetoothPermission: requestBluetoothPermission,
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
  List<Detection> _availableSamples() {
    final now = DateTime.now();
    final clearedAt = _samplesClearedAt;
    return List.unmodifiable(
      _samples.where(
        (entry) =>
            !entry.time.isAfter(now) &&
            (clearedAt == null || entry.time.isAfter(clearedAt)),
      ),
    );
  }

  @override
  FrameConnection get connection =>
      _connection == FrameConnection.connected &&
          !_device.isAuthorized(_session)
      ? FrameConnection.disconnected
      : _connection;

  @override
  FrameLocation? get location => _position.location;

  @override
  Duration? get fixedUtcOffset => _position.utcOffset;

  DateTime? lastTimeSyncedAt;
  bool _syncInterrupted = false;

  @override
  late DetectionLog log = _hasDemoSummaries && isConnected
      ? DetectionLog(_availableSamples())
      : DetectionLog.empty;

  @override
  String get name => _device.name;

  @override
  String get firmwareVersion => _device.firmwareVersion;

  Timer? _syncTimer;
  Completer<void>? _syncCompletion;
  DateTime? _lastSyncedAt;

  @override
  bool get isSyncing => _syncTimer != null || _hitSyncInProgress != null;

  @override
  bool get canSyncHistory => isConnected && !_historyUnavailable;
  @override
  bool get canClearLocalHistory => !_historyUnavailable;

  bool get _hasDemoSummaries => _historySync == null && !_historyUnavailable;

  @override
  List<RecognitionWindow> get recognitionWindows => _plan.windows;

  @override
  RecognitionScheduleMode get recognitionScheduleMode => _plan.mode;

  @override
  bool get recognitionStopped => !_plan.enabled;

  @override
  int get recognitionWindowLimit => _device.planWindowLimit;

  @override
  String get recognitionLabel => isConnected
      ? _device.readRecognition(_session).label
      : DeviceRecognition.unavailable.label;

  @override
  Iterable<({int start, int end})> get recognitionCoverage => _plan.coverage;

  @override
  void setRecognitionSchedule(Iterable<RecognitionWindow> windows) =>
      _applyRecognitionPlan(_plan.copyWith(windows: windows));

  @override
  void setRecognitionScheduleMode(RecognitionScheduleMode mode) =>
      _applyRecognitionPlan(_plan.copyWith(mode: mode));

  @override
  void setRecognitionStopped(bool stopped) =>
      _applyRecognitionPlan(_plan.copyWith(enabled: !stopped));

  void _applyRecognitionPlan(RecognitionPlan plan) {
    _plan = _device.writePlan(_session, plan);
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
  Future<void> reconnect() async {
    try {
      _acceptSession(_device.reconnect(_clientId));
    } on FramePairingFailure {
      disconnect(pairingRejected: true);
      rethrow;
    }
  }

  void connect() => _acceptSession(_device.bind(_clientId));

  /// 配对和重连通过授权后先独立校时，再读回设备真正生效的位置和计划。
  void _acceptSession(Object session) {
    if (_connection == FrameConnection.unpaired && _hasDemoSummaries) {
      log = DetectionLog(_availableSamples());
      _lastSyncedAt = DateTime.now();
    }
    _connectionRevision++;
    _session = session;
    final utc = _utcNow().toUtc();
    if (_device.syncUtc(session, utc)) {
      lastTimeSyncedAt = utc;
    } else {
      debugPrint('相框未确认 UTC 校时');
    }
    _position = _device.readPosition(session);
    _plan = _device.readPlan(session);
    _connection = FrameConnection.connected;
    notifyListeners();
  }

  void disconnect({bool pairingRejected = false}) {
    _connectionRevision++;
    _device.disconnect(_session);
    _session = null;
    _syncInterrupted = _syncInterrupted || isSyncing;
    _cancelSync();
    _connection = pairingRejected
        ? FrameConnection.pairingError
        : FrameConnection.disconnected;
    notifyListeners();
  }

  @override
  Future<void> clearLocalHistory() async {
    if (!canClearLocalHistory) throw StateError('本地记录不可用');
    if (_clearingLocalHistory) return;
    _clearingLocalHistory = true;
    try {
      await _historySync?.store.clearLocalHistory();
      _localHistoryRevision++;
      _samplesClearedAt = DateTime.now();
      _cancelSync();
      log = DetectionLog.empty;
      _lastSyncedAt = null;
      _syncInterrupted = false;
      if (!_disposed) notifyListeners();
    } finally {
      _clearingLocalHistory = false;
    }
  }

  @override
  Future<void> syncHistory() async {
    if (!canSyncHistory || _clearingLocalHistory) return;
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
    final revision = _localHistoryRevision;
    try {
      final stored = await historySync.store.readLog(historySync.deviceId);
      if (_disposed || revision != _localHistoryRevision) return;
      log = projectHitLog(stored);
      notifyListeners();
    } catch (error) {
      if (_disposed || revision != _localHistoryRevision) return;
      _syncInterrupted = true;
      notifyListeners();
      debugPrint('读取本地识别记录失败: $error');
    }
  }

  Future<void> _syncHitLog(HitLogSynchronizer sync, int revision) async {
    BigInt? publishedGeneration;
    final historyRevision = _localHistoryRevision;
    bool sessionIsCurrent() =>
        !_disposed &&
        isConnected &&
        revision == _connectionRevision &&
        !_clearingLocalHistory &&
        historyRevision == _localHistoryRevision;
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
      if (_clearingLocalHistory || historyRevision != _localHistoryRevision) {
        return;
      }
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
    _position = _device.writePosition(_session, value);
    notifyListeners();
  }

  void preview({required bool paired, FrameLocation? savedLocation}) {
    _connectionRevision++;
    _cancelSync();
    _syncInterrupted = false;
    if (paired) {
      _acceptSession(_device.bind(_clientId));
      if (location != savedLocation) setLocation(savedLocation);
      return;
    }
    _device.resetBinding();
    _session = null;
    _connection = FrameConnection.unpaired;
    _position = const FramePosition(null, null);
    lastTimeSyncedAt = null;
    if (_hasDemoSummaries) {
      log = DetectionLog.empty;
      _lastSyncedAt = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _device.disconnect(_session);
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
  const DemoFramePairingTransport({
    this.onPaired,
    this.showBrowserChooser = false,
    this.requestBluetoothPermission,
  });

  final VoidCallback? onPaired;
  final bool showBrowserChooser;
  final Future<void> Function()? requestBluetoothPermission;

  @override
  Future<String?> Function()? get previewBrowserChooser =>
      kIsWeb && showBrowserChooser ? selectBrowserFrame : null;

  static const candidate = PairingCandidate(
    'demo-frame',
    DemoFrame.demoName,
    subtitle: '演示相框',
  );

  @override
  Future<List<PairingCandidate>> scan() async {
    await requestBluetoothPermission?.call();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    return const [candidate];
  }

  @override
  PairingCandidate? fromCode(String value) =>
      value == DemoFrame.pairingCode ? candidate : null;

  @override
  Future<void> pair(PairingCandidate candidate) async {
    // QR pairing can reach this step without a preceding search.
    await requestBluetoothPermission?.call();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (candidate.id != DemoFramePairingTransport.candidate.id) {
      throw FramePairingFailure.connectionFailed;
    }
    onPaired?.call();
  }
}
