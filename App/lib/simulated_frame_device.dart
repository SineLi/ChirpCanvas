import 'frame_controller.dart';
import 'frame_location.dart';
import 'frame_pairing.dart';

/// 主机模拟的相框。会话和已保存配置分开放置，模拟断电重启及长按恢复出厂。
class SimulatedFrameDevice {
  SimulatedFrameDevice({
    this.name = '窗边相框',
    this.firmwareVersion = '0.1.0-demo',
    this.planWindowLimit = 16,
    Duration Function()? monotonicTime,
    Duration? initialUtcOffset,
  }) : _monotonicTime = monotonicTime ?? _startStopwatch(),
       _position = FramePosition(null, initialUtcOffset);

  final String name;
  final String firmwareVersion;
  final int planWindowLimit;
  final Duration Function() _monotonicTime;
  String? _owner;
  Object? _activeSession;
  FramePosition _position;
  RecognitionPlan _plan = RecognitionPlan();
  DateTime? _utcAtSync;
  Duration? _ticksAtSync;

  bool recognitionReady = true;
  bool acceptClockWrites = true;
  bool acceptConfigWrites = true;

  static Duration Function() _startStopwatch() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  /// 搜索和扫码共用这条绑定规则。重复绑定原对象不会生成第二个所有者。
  Object bind(String client) {
    final owner = _owner;
    if (owner != null && owner != client) {
      throw FramePairingFailure.boundElsewhere;
    }
    _owner = client;
    return _openSession();
  }

  Object reconnect(String client) {
    if (client != _owner) throw FramePairingFailure.authorizationFailed;
    return _openSession();
  }

  Object _openSession() => _activeSession = Object();

  bool isAuthorized(Object? session) =>
      session != null && identical(session, _activeSession);

  void _requireAuthorization(Object? session) {
    if (!isAuthorized(session)) throw FramePairingFailure.authorizationFailed;
  }

  void disconnect(Object? session) {
    if (isAuthorized(session)) _activeSession = null;
  }

  void restart() => _activeSession = null;

  /// 模拟恢复动作仅清除绑定。识别日志由模拟日志设备单独换世代。
  void resetBinding() {
    restart();
    _owner = null;
  }

  /// TIME-01。只有设备确认应用后，控制器才记录校时成功。
  bool syncUtc(Object? session, DateTime utc) {
    _requireAuthorization(session);
    if (!acceptClockWrites || !utc.isUtc) return false;
    _utcAtSync = utc;
    _ticksAtSync = _monotonicTime();
    return true;
  }

  FramePosition readPosition(Object? session) {
    _requireAuthorization(session);
    return _position;
  }

  /// 位置和固定偏移一起更新。清除位置时仍使用上次生效的偏移（LOC-01）。
  FramePosition writePosition(Object? session, FrameLocation? location) {
    _requireAuthorization(session);
    if (!acceptConfigWrites) throw FrameWriteFailure.persistenceFailed;
    if (location == null) {
      return _position = FramePosition(null, _position.utcOffset);
    }
    final offset = location.utcOffset;
    if (!location.latitude.isFinite ||
        !location.longitude.isFinite ||
        location.latitude.abs() > 90 ||
        location.longitude.abs() > 180 ||
        offset.inMinutes.abs() > 14 * 60) {
      throw FrameWriteFailure.invalidLocation;
    }
    return _position = FramePosition(location, offset);
  }

  RecognitionPlan readPlan(Object? session) {
    _requireAuthorization(session);
    return _plan;
  }

  /// REC-02。先验证全份计划，再一次生效；失败时继续运行前一份计划。
  RecognitionPlan writePlan(Object? session, RecognitionPlan plan) {
    _requireAuthorization(session);
    if (plan.windows.length > planWindowLimit) {
      throw FrameWriteFailure.planTooLong;
    }
    if (plan.windows.toSet().length != plan.windows.length ||
        plan.windows.any((window) => window.start == window.end)) {
      throw FrameWriteFailure.invalidPlan;
    }
    if (!acceptConfigWrites) throw FrameWriteFailure.persistenceFailed;
    return _plan = plan;
  }

  DeviceRecognition readRecognition(Object? session) {
    _requireAuthorization(session);
    if (!recognitionReady) return DeviceRecognition.unavailable;
    if (!_plan.enabled) return DeviceRecognition.stopped;
    final utcAtSync = _utcAtSync;
    if (utcAtSync == null) return DeviceRecognition.paused;
    final local = utcAtSync
        .add(_monotonicTime() - _ticksAtSync!)
        .add(_position.utcOffset ?? Duration.zero);
    return _plan.includesMinute(local.hour * 60 + local.minute)
        ? DeviceRecognition.running
        : DeviceRecognition.paused;
  }
}
