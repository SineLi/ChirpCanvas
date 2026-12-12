import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'android_ble_wire.dart';
import 'ble_link.dart';
import 'detection.dart';
import 'frame_controller.dart';
import 'frame_location.dart';
import 'frame_pairing.dart';
import 'hit_log_projection.dart';
import 'hit_log_protocol.dart';
import 'hit_log_store.dart';
import 'hit_log_sync.dart';

/// Controller for the frame's BLE UART protocol.
class BleFrame extends FrameController {
  BleFrame({
    required this.transport,
    required HitLogStore? historyStore,
    required this.readPhoneLocation,
    FrameLocation? savedLocation,
    Duration? savedOffset,
  }) : _historyStore = historyStore,
       _position = FramePosition(savedLocation, savedOffset) {
    unawaited(_restoreBinding());
  }

  static const _bind = 1;
  static const _getDeviceInfo = 2;
  static const _getStatus = 3;
  static const _syncTime = 4;
  static const _getLocation = 5;
  static const _setLocation = 6;
  static const _clearLocation = 7;
  static const _setTimezone = 8;
  static const _getPlan = 9;
  static const _setPlan = 10;
  static const _getFrameIdentity = 14;
  static const _planLimit = 16;
  static const _statusRefreshInterval = Duration(seconds: 5);
  static const _statusPollsPerHistoryRefresh = 3;
  static const _connectionCheckTimeout = Duration(seconds: 4);

  final HitLogStore? _historyStore;
  final BleGattTransport transport;
  late final _ble = BleLink(transport, _onDisconnected);
  late final _pairing = _BlePairing(this);
  FramePosition _position;
  RecognitionPlan _plan = RecognitionPlan();
  DeviceRecognition _recognition = DeviceRecognition.unavailable;
  FrameConnection _connection = FrameConnection.unpaired;
  String? _boundAddress;
  String? _resetIdentity;
  String _name = 'ChirpCanvas';
  String _firmwareVersion = '';
  HitLogSynchronizer? _history;
  Future<void>? _historyRequest;
  bool _historyProjectionPending = false;
  bool _clearingLocalHistory = false;
  int _localHistoryRevision = 0;
  DateTime? _lastSynced;
  bool _syncInterrupted = false;
  bool _opening = false;
  bool _rediscovering = false;
  bool _canCancelPairing = false;
  int _connectionAttempt = 0;
  bool _disposed = false;
  bool _foregroundRefreshActive = true;
  bool _refreshingStatus = false;
  bool _historyRefreshRequested = false;
  Timer? _refreshTimer;
  int _revision = 0;

  @override
  FramePairingTransport get pairingTransport => _pairing;
  @override
  FrameConnection get connection => _connection;
  @override
  String get name => _name;
  @override
  String get firmwareVersion => _firmwareVersion;
  @override
  FrameLocation? get location => _position.location;
  @override
  Duration? get fixedUtcOffset => _position.utcOffset;
  @override
  final ReadPhoneLocation? readPhoneLocation;
  @override
  DetectionLog log = DetectionLog.empty;
  @override
  bool get isSyncing => _historyRequest != null;
  @override
  bool get canSyncHistory => isConnected && _history != null;
  @override
  bool get canClearLocalHistory => _historyStore != null;
  @override
  List<RecognitionWindow> get recognitionWindows => _plan.windows;
  @override
  RecognitionScheduleMode get recognitionScheduleMode => _plan.mode;
  @override
  bool get recognitionStopped => !_plan.enabled;
  @override
  String get recognitionLabel =>
      (isConnected ? _recognition : DeviceRecognition.unavailable).label;
  @override
  int get recognitionWindowLimit => _planLimit;
  @override
  Iterable<({int start, int end})> get recognitionCoverage => _plan.coverage;

  @override
  String syncLabel(DateTime now) {
    if (isSyncing) return '同步中';
    if (_syncInterrupted) return '同步未完成';
    if (_historyStore == null) return '本地记录不可用';
    if (isConnected && _history == null) return '相框未提供逐窗日志';
    final last = _lastSynced;
    if (last == null) return '待同步';
    final minutes = now.difference(last).inMinutes;
    return minutes <= 0 ? '刚刚' : '$minutes分钟前';
  }

  Future<void> _restoreBinding() async {
    try {
      final address = await _ble.boundAddress();
      if (_disposed || address == null || _opening || _boundAddress != null) {
        return;
      }
      _boundAddress = address;
      _connection = FrameConnection.disconnected;
      _changed();
      await _restoreLog(address);
      if (!_disposed && !_opening && !isConnected && _boundAddress == address) {
        await _connect(address, allowDeviceChooser: false);
      }
    } catch (error) {
      debugPrint(
        'ChirpBLE: unable to resume saved pairing (${error.runtimeType})',
      );
    }
  }

  @override
  Future<void> reconnect() async {
    final address = _boundAddress;
    if (address == null) throw FramePairingFailure.authorizationFailed;
    if (isConnected) return;
    await _connect(address, allowDeviceChooser: transport.usesDeviceChooser);
  }

  @override
  bool get canRediscover => transport.canRediscover && _boundAddress != null;

  bool get _hasBrowserBinding =>
      transport.usesDeviceChooser && _boundAddress != null;

  @override
  Future<void> rediscover() async {
    final address = _boundAddress;
    if (address == null || !transport.canRediscover) {
      throw FramePairingFailure.boundFrameNotVerified;
    }
    if (!isConnected) await _connect(address, mode: BleConnectMode.rediscover);
  }

  @override
  Future<void> cancelRediscovery() async {
    if (!_rediscovering) return;
    _connectionAttempt++;
    await _dropLink();
  }

  Future<void> _cancelPairing() async {
    if (!_canCancelPairing) return;
    _connectionAttempt++;
    await _dropLink();
  }

  Future<void> _connect(
    String address, {
    String? confirmationCode,
    bool allowDeviceChooser = false,
    BleConnectMode mode = BleConnectMode.reconnect,
    bool resumeOnly = false,
  }) async {
    if (_opening) throw FramePairingFailure.connectionFailed;
    _opening = true;
    final attempt = ++_connectionAttempt;
    final rediscovering = _rediscovering = mode == BleConnectMode.rediscover;
    final pairing = confirmationCode != null || resumeOnly;
    final browserRepair = _hasBrowserBinding && pairing;
    _canCancelPairing = (transport.canRediscover && pairing) || browserRepair;
    void checkAttempt() {
      if (_disposed || attempt != _connectionAttempt) {
        throw FramePairingFailure.selectionCanceled;
      }
    }

    var authorized = false;
    var staged = false;
    var syncTime = !rediscovering;
    var requireValidTime = !rediscovering;
    var bindingAddress = address;
    var codeToSend = confirmationCode;
    String? frameIdentity;
    try {
      final owner = await _ble.owner();
      checkAttempt();
      if (rediscovering) {
        final expected = await transport.bindingIdentity(address);
        frameIdentity = await _findBoundFrame(address, expected, checkAttempt);
        checkAttempt();
        final status = await _readBindingStatus();
        checkAttempt();
        if (!status.bound) {
          if (expected == null) throw FramePairingFailure.boundFrameNotVerified;
          // Only a verified match may open the reset recovery path. No
          // owner, clock or configuration is sent until the code is entered.
          _resetIdentity = expected;
          throw FramePairingFailure.pairingReset;
        }
        // Legacy addresses alone are insufficient to authorize a clock write.
        requireValidTime = expected != null;
        syncTime = requireValidTime && !status.timeValid;
      } else {
        await _ble.connect(
          address,
          allowDeviceChooser: allowDeviceChooser,
          mode: mode,
        );
        if (transport.canRediscover) {
          frameIdentity = await _readFrameIdentity();
          final expected = pairing
              ? _resetIdentity
              : await transport.bindingIdentity(address);
          if (expected != null && frameIdentity != expected) {
            throw FramePairingFailure.boundFrameNotVerified;
          }
        }
      }
      if (browserRepair) {
        // A bound board may accept the original owner and ignore the code.
        // Check before prompting and again on the link that will send Bind.
        final status = await _readBindingStatus();
        checkAttempt();
        if (status.bound) throw FramePairingFailure.browserFrameStillBound;
        if (resumeOnly) throw FramePairingFailure.confirmationRequired;
      } else if (transport.canRediscover && pairing) {
        final status = await _readBindingStatus();
        checkAttempt();
        if (status.bound) {
          final pending = await transport.pendingPairing(frameIdentity);
          if (pending == null) throw FramePairingFailure.boundElsewhere;
          bindingAddress = pending;
          codeToSend = null;
        } else if (resumeOnly) {
          throw FramePairingFailure.confirmationRequired;
        } else {
          // Record the verified target before the board can commit its side.
          bindingAddress = await transport.stagePairing(frameIdentity);
          staged = true;
        }
      }
      checkAttempt();
      // Once the code is sent, the board may persist the binding before replying.
      _canCancelPairing = false;
      await _ble.request(
        _bind,
        body: Uint8List.fromList([
          ...owner,
          if (codeToSend != null) ...ascii.encode(codeToSend),
        ]),
      );
      checkAttempt();
      authorized = true;
      if (pairing && !browserRepair) {
        await _commitPairing(bindingAddress, frameIdentity);
      }
      if (syncTime) {
        await _ble.request(_syncTime, body: encodeBleUtc(DateTime.now()));
      }
      final info = await _ble.request(_getDeviceInfo);
      if (info.length != 32) throw const FormatException('设备信息长度无效');
      final name = _readText(info, 0, 16);
      final firmware = _readText(info, 16, 24);
      final fields = ByteData.sublistView(info);
      final supportsHistory =
          frameLogSupport(
            fields.getUint16(24, Endian.little),
            fields.getUint32(28, Endian.little),
          ) ==
          FrameLogSupport.hitWindows;
      final position = await _readPosition(_position.location);
      final plan = await _readPlan();
      final status = await _ble.request(_getStatus);
      if (status.length != 12 ||
          (requireValidTime && status[1] != 1) ||
          status[3] != 1) {
        throw const FormatException('相框未确认已校时或绑定');
      }
      if (_disposed || !_ble.isConnected) {
        throw FramePairingFailure.connectionFailed;
      }
      checkAttempt();
      if (browserRepair) {
        // Only replace the old device and history key after the new
        // session has passed all checks, including the final status read.
        await _commitPairing(bindingAddress, frameIdentity);
        checkAttempt();
      } else if (transport.canRediscover && !pairing) {
        await transport.rememberConnectionMapping(
          bindingAddress,
          frameIdentity,
        );
        checkAttempt();
        if (!_ble.isConnected) throw FramePairingFailure.connectionFailed;
      }
      _name = name;
      _firmwareVersion = firmware;
      _position = position;
      _plan = plan;
      _recognition = _decodeRecognition(status[0]);
      // A browser binding survives a GATT close during the successful save.
      // Publish that frame's cache even when it needs a new link to sync.
      final connected = _ble.isConnected;
      final store = _historyStore;
      _history = connected && supportsHistory && store != null
          ? HitLogSynchronizer(
              deviceId: bindingAddress,
              client: HitLogProtocolClient(_ble.exchange),
              store: store,
            )
          : null;
      _revision++;
      _resetIdentity = null;
      _connection = connected
          ? FrameConnection.connected
          : FrameConnection.disconnected;
      if (connected) _startForegroundRefresh();
      _changed();
      unawaited(_restoreLog(bindingAddress));
    } catch (error) {
      if (staged &&
          !authorized &&
          error is BleDeviceFailure &&
          error.status == 2) {
        // A definite code rejection cannot have committed the binding.
        // Preserve the intent for lost replies and uncertain storage errors.
        try {
          await transport.discardPairing(frameIdentity);
        } catch (_) {
          // Cleanup must not obscure the rejection or keep the link open.
        }
      }
      await _dropLink();
      if (attempt != _connectionAttempt) {
        throw FramePairingFailure.selectionCanceled;
      }
      final failure = switch (error) {
        BleDeviceFailure(status: 2) =>
          codeToSend == null || authorized
              ? FramePairingFailure.authorizationFailed
              : FramePairingFailure.invalidConfirmationCode,
        BleDeviceFailure(status: 3) => FramePairingFailure.boundElsewhere,
        FramePairingFailure failure => failure,
        _ => FramePairingFailure.connectionFailed,
      };
      // An uncommitted browser candidate cannot invalidate the saved frame.
      if (browserRepair ||
          failure == FramePairingFailure.confirmationRequired) {
        throw failure;
      }
      if (rediscovering &&
          (failure == FramePairingFailure.authorizationFailed ||
              failure == FramePairingFailure.boundElsewhere)) {
        throw FramePairingFailure.boundFrameNotVerified;
      }
      if (rediscovering && failure != FramePairingFailure.pairingReset) {
        throw failure;
      }
      _connection = _boundAddress == null
          ? FrameConnection.unpaired
          : _resetIdentity != null ||
                failure == FramePairingFailure.authorizationFailed ||
                failure == FramePairingFailure.boundElsewhere
          ? FrameConnection.pairingError
          : FrameConnection.disconnected;
      _changed();
      throw failure;
    } finally {
      _canCancelPairing = false;
      _rediscovering = false;
      _opening = false;
    }
  }

  Future<void> _commitPairing(String address, String? identity) async {
    await transport.commitPairing(address, identity);
    if (_boundAddress != address) {
      log = DetectionLog.empty;
      _lastSynced = null;
      _syncInterrupted = false;
      _historyProjectionPending = false;
    }
    _boundAddress = address;
    _resetIdentity = null;
  }

  Future<({bool bound, bool timeValid})> _readBindingStatus() async {
    final status = await _ble.request(_getStatus);
    if (status.length != 12 || status[1] > 1 || status[3] > 1) {
      throw FramePairingFailure.connectionFailed;
    }
    return (bound: status[3] == 1, timeValid: status[1] == 1);
  }

  Future<String?> _readFrameIdentity() async {
    try {
      final bytes = await _ble.request(
        _getFrameIdentity,
        timeout: const Duration(seconds: 3),
      );
      if (bytes.length != 16 || !bytes.any((byte) => byte != 0)) {
        throw FramePairingFailure.boundFrameNotVerified;
      }
      return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    } on BleDeviceFailure catch (error) {
      if (error.status == 1) {
        return null; // Older firmware has no identity message.
      }
      throw FramePairingFailure.boundFrameNotVerified;
    }
  }

  Future<String?> _findBoundFrame(
    String address,
    String? expected,
    VoidCallback checkAttempt,
  ) async {
    Future<bool> matches(String id, BleConnectMode mode) async {
      checkAttempt();
      try {
        await _ble.connect(id, mode: mode);
        checkAttempt();
        final actual = await _readFrameIdentity();
        checkAttempt();
        if (actual == expected) return true;
      } on FramePairingFailure catch (failure) {
        if (failure == FramePairingFailure.permissionDenied ||
            failure == FramePairingFailure.bluetoothOff ||
            failure == FramePairingFailure.scanStopFailed ||
            failure == FramePairingFailure.selectionCanceled) {
          rethrow;
        }
      } on TimeoutException {
        // A silent peer does not invalidate the rest of the scan.
      } on FormatException {
        // A malformed reply belongs to this link only.
      }
      await _dropLink();
      checkAttempt();
      return false;
    }

    checkAttempt();
    if (expected == null) {
      // Legacy bindings may upgrade on an exact address match only.
      await _ble.connect(address, mode: BleConnectMode.rediscover);
      checkAttempt();
      return _readFrameIdentity();
    }
    if (await matches(address, BleConnectMode.rediscover)) return expected;
    checkAttempt();
    final candidates = await transport.scan();
    for (final id in candidates.map((candidate) => candidate.id).toSet()) {
      if (await matches(id, BleConnectMode.nearbyPairing)) {
        return expected;
      }
    }
    throw FramePairingFailure.boundFrameNotVerified;
  }

  Future<void> _dropLink() async {
    try {
      await _ble.disconnect();
    } catch (error) {
      debugPrint('ChirpBLE: disconnect failed (${error.runtimeType})');
    }
  }

  void _onDisconnected() {
    _stopForegroundRefresh();
    _revision++;
    _history = null;
    if (isConnected) {
      _connection = FrameConnection.disconnected;
      _changed();
    }
  }

  void setForegroundRefreshActive(bool active) {
    if (_foregroundRefreshActive == active) return;
    _foregroundRefreshActive = active;
    if (active && isConnected) {
      _startForegroundRefresh();
      unawaited(_refreshFrame(refreshHistory: true));
    } else {
      _stopForegroundRefresh();
    }
  }

  void _startForegroundRefresh() {
    if (!_foregroundRefreshActive) return;
    _refreshTimer ??= Timer.periodic(_statusRefreshInterval, (timer) {
      final refreshHistory = timer.tick % _statusPollsPerHistoryRefresh == 0;
      unawaited(_refreshFrame(refreshHistory: refreshHistory));
    });
  }

  void _stopForegroundRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _historyRefreshRequested = false;
  }

  Future<void> _refreshFrame({required bool refreshHistory}) async {
    if (!isConnected) return;
    _historyRefreshRequested |= refreshHistory;
    if (_refreshingStatus) return;
    _refreshingStatus = true;
    final revision = _revision;
    bool current() => !_disposed && revision == _revision && isConnected;
    try {
      final status = await _ble.request(
        _getStatus,
        timeout: _connectionCheckTimeout,
      );
      if (status.length != 12 || status[3] != 1) {
        throw const FormatException('相框未返回有效的绑定状态');
      }
      if (!current()) return;
      final recognition = _decodeRecognition(status[0]);
      if (recognition != _recognition) {
        _recognition = recognition;
        _changed();
      }
      final syncHistory = _historyRefreshRequested;
      _historyRefreshRequested = false;
      if (syncHistory && _foregroundRefreshActive && canSyncHistory) {
        unawaited(_startHistorySync(automatic: true));
      }
    } catch (_) {
      if (current()) await _dropLink();
    } finally {
      _refreshingStatus = false;
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  static String _readText(Uint8List data, int start, int end) => utf8.decode(
    data.sublist(start, end).takeWhile((byte) => byte != 0).toList(),
  );

  static DeviceRecognition _decodeRecognition(int status) => switch (status) {
    0 => DeviceRecognition.stopped,
    1 => DeviceRecognition.paused,
    2 => DeviceRecognition.running,
    _ => DeviceRecognition.unavailable,
  };

  Future<FramePosition> _readPosition(FrameLocation? requestedLocation) async {
    final response = await _ble.request(_getLocation);
    if (response.length != 14 || response[0] > 1 || response[9] > 1) {
      throw const FormatException('设备位置长度或标志无效');
    }
    final data = ByteData.sublistView(response);
    final offset = response[9] == 0
        ? null
        : Duration(seconds: data.getInt32(10, Endian.little));
    if (response[0] == 0) return FramePosition(null, offset);
    final latitude = data.getInt32(1, Endian.little) / 1e7;
    final longitude = data.getInt32(5, Endian.little) / 1e7;
    if (requestedLocation != null &&
        (requestedLocation.latitude - latitude).abs() <= 2e-7 &&
        (requestedLocation.longitude - longitude).abs() <= 2e-7) {
      return FramePosition(requestedLocation, offset);
    }
    final label = FrameLocation.phone(
      latitude,
      longitude,
      offset ?? Duration.zero,
    );
    return FramePosition(label, offset);
  }

  @override
  Future<void> setLocation(FrameLocation? value) async {
    if (!isConnected) throw FramePairingFailure.connectionFailed;
    try {
      try {
        if (value == null) {
          await _ble.request(_clearLocation);
        } else {
          final timezone = ByteData(4)
            ..setInt32(0, value.utcOffset.inSeconds, Endian.little);
          await _ble.request(_setTimezone, body: timezone.buffer.asUint8List());
          final coordinates = ByteData(8)
            ..setInt32(0, (value.latitude * 1e7).round(), Endian.little)
            ..setInt32(4, (value.longitude * 1e7).round(), Endian.little);
          await _ble.request(
            _setLocation,
            body: coordinates.buffer.asUint8List(),
          );
        }
      } on BleDeviceFailure catch (error) {
        try {
          _position = await _readPosition(location);
          _changed();
        } catch (readError) {
          debugPrint(
            'ChirpBLE: position rollback read failed (${readError.runtimeType})',
          );
        }
        throw error.status == 4
            ? FrameWriteFailure.invalidLocation
            : FrameWriteFailure.persistenceFailed;
      }
      _position = await _readPosition(value);
      _changed();
    } on FrameWriteFailure {
      rethrow;
    } on FramePairingFailure {
      rethrow;
    } on BleDeviceFailure catch (error) {
      throw _deviceErrorAsPairingFailure(error);
    } catch (_) {
      throw FramePairingFailure.connectionFailed;
    }
  }

  Future<RecognitionPlan> _readPlan() async {
    final response = await _ble.request(_getPlan);
    if (response.length < 3 ||
        response[0] > 1 ||
        response[1] >= RecognitionScheduleMode.values.length ||
        response[2] > _planLimit ||
        response.length != 3 + response[2] * 4) {
      throw const FormatException('设备计划长度或标志无效');
    }
    final data = ByteData.sublistView(response);
    TimeOfDay timeAt(int offset) {
      final minute = data.getUint16(offset, Endian.little);
      if (minute >= Duration.minutesPerDay) {
        throw const FormatException('设备计划时段无效');
      }
      return TimeOfDay(hour: minute ~/ 60, minute: minute % 60);
    }

    return RecognitionPlan(
      enabled: response[0] == 1,
      mode: RecognitionScheduleMode.values[response[1]],
      windows: [
        for (var offset = 3; offset < response.length; offset += 4)
          RecognitionWindow(timeAt(offset), timeAt(offset + 2)),
      ],
    );
  }

  @override
  Future<void> setRecognitionSchedule(Iterable<RecognitionWindow> windows) =>
      _writePlan(_plan.copyWith(windows: windows));

  @override
  Future<void> setRecognitionScheduleMode(RecognitionScheduleMode mode) =>
      _writePlan(_plan.copyWith(mode: mode));

  @override
  Future<void> setRecognitionStopped(bool stopped) =>
      _writePlan(_plan.copyWith(enabled: !stopped));

  Future<void> _writePlan(RecognitionPlan plan) async {
    if (!isConnected) throw FramePairingFailure.connectionFailed;
    if (plan.windows.length > _planLimit) throw FrameWriteFailure.planTooLong;
    final data = ByteData(3 + plan.windows.length * 4)
      ..setUint8(0, plan.enabled ? 1 : 0)
      ..setUint8(1, plan.mode.index)
      ..setUint8(2, plan.windows.length);
    for (final (index, window) in plan.windows.indexed) {
      data.setUint16(3 + index * 4, window.startMinute, Endian.little);
      data.setUint16(5 + index * 4, window.endMinute, Endian.little);
    }
    try {
      try {
        await _ble.request(_setPlan, body: data.buffer.asUint8List());
      } on BleDeviceFailure catch (error) {
        try {
          _plan = await _readPlan();
          _changed();
        } catch (readError) {
          debugPrint(
            'ChirpBLE: plan rollback read failed (${readError.runtimeType})',
          );
        }
        throw error.status == 4
            ? FrameWriteFailure.invalidPlan
            : FrameWriteFailure.persistenceFailed;
      }
      _plan = await _readPlan();
      final status = await _ble.request(_getStatus);
      if (status.length != 12) throw const FormatException('设备状态长度无效');
      _recognition = _decodeRecognition(status[0]);
      _changed();
    } on FrameWriteFailure {
      rethrow;
    } on FramePairingFailure {
      rethrow;
    } on BleDeviceFailure catch (error) {
      throw _deviceErrorAsPairingFailure(error);
    } catch (_) {
      throw FramePairingFailure.connectionFailed;
    }
  }

  static FramePairingFailure _deviceErrorAsPairingFailure(
    BleDeviceFailure error,
  ) => switch (error.status) {
    2 => FramePairingFailure.authorizationFailed,
    3 => FramePairingFailure.boundElsewhere,
    _ => FramePairingFailure.connectionFailed,
  };

  Future<void> _restoreLog(String address) async {
    final store = _historyStore;
    if (store == null) return;
    final revision = _localHistoryRevision;
    try {
      final saved = await store.readLog(address);
      if (_boundAddress != address ||
          _disposed ||
          revision != _localHistoryRevision) {
        return;
      }
      log = projectHitLog(saved);
      _historyProjectionPending = false;
      _changed();
    } catch (error) {
      debugPrint('ChirpBLE: cache read failed (${error.runtimeType})');
    }
  }

  @override
  Future<void> clearLocalHistory() async {
    final store = _historyStore;
    if (store == null) throw StateError('本地记录不可用');
    if (_clearingLocalHistory) return;
    _clearingLocalHistory = true;
    try {
      await store.clearLocalHistory();
      _localHistoryRevision++;
      log = DetectionLog.empty;
      _lastSynced = null;
      _syncInterrupted = false;
      _historyProjectionPending = false;
      _changed();
    } finally {
      _clearingLocalHistory = false;
    }
  }

  @override
  Future<void> syncHistory() => _startHistorySync(automatic: false);

  Future<void> _startHistorySync({required bool automatic}) async {
    final sync = _history;
    if (!isConnected || sync == null || _clearingLocalHistory) return;
    if (_historyRequest case final active?) return active;
    _syncInterrupted = false;
    final request = _historyRequest = _syncHistory(
      sync,
      _revision,
      automatic: automatic,
    );
    _changed();
    return request;
  }

  Future<void> _syncHistory(
    HitLogSynchronizer sync,
    int revision, {
    required bool automatic,
  }) async {
    final historyRevision = _localHistoryRevision;
    bool connected() => isConnected && revision == _revision && !_disposed;
    bool current() =>
        connected() &&
        historyRevision == _localHistoryRevision &&
        !_clearingLocalHistory &&
        (!automatic || _foregroundRefreshActive);
    BigInt? visibleGeneration;
    try {
      await sync.sync(
        sessionIsCurrent: current,
        onPageCommitted: (generation) async {
          if (historyRevision != _localHistoryRevision) return;
          _historyProjectionPending = true;
          if (!current()) return;
          if (visibleGeneration == generation) return;
          visibleGeneration = generation;
          await _restoreLog(sync.deviceId);
        },
      );
      if (current()) _lastSynced = DateTime.now();
    } on HitLogSessionEnded {
      if (historyRevision == _localHistoryRevision) {
        _syncInterrupted = !connected();
      }
    } on HitLogProtocolFailure catch (failure) {
      if (_clearingLocalHistory || historyRevision != _localHistoryRevision) {
        return;
      }
      _syncInterrupted = true;
      if (failure.status == HitLogStatus.unauthorized && connected()) {
        _connection = FrameConnection.pairingError;
        _changed();
        await _dropLink();
      }
    } catch (error) {
      if (_clearingLocalHistory || historyRevision != _localHistoryRevision) {
        return;
      }
      _syncInterrupted = true;
      debugPrint('ChirpBLE: history sync interrupted (${error.runtimeType})');
    } finally {
      if (_boundAddress == sync.deviceId &&
          (!automatic || _historyProjectionPending)) {
        await _restoreLog(sync.deviceId);
      }
      _historyRequest = null;
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopForegroundRefresh();
    _ble.dispose();
    super.dispose();
  }
}

class _BlePairing extends FramePairingTransport {
  const _BlePairing(this.frame);

  final BleFrame frame;

  @override
  bool get needsConfirmationCode => true;

  @override
  bool get usesDeviceChooser => frame.transport.usesDeviceChooser;

  @override
  bool get offersQrFallback => frame.transport.canRediscover;

  @override
  PairingCandidate? fromCode(String value) {
    if (usesDeviceChooser) return null;
    final pairing = parseAndroidBlePairingQr(value);
    return pairing == null
        ? null
        : PairingCandidate(
            pairing.address,
            'ChirpCanvas',
            confirmationCode: pairing.code,
            fromQrCode: true,
          );
  }

  @override
  Future<List<PairingCandidate>> scan() => frame._ble.scan();

  @override
  Future<void> cancelScan() => frame.transport.cancelScan();

  @override
  Future<void> cancelPairing() => frame._cancelPairing();

  @override
  Future<bool> resumePairing(
    PairingCandidate candidate, {
    required bool Function() pageIsCurrent,
  }) async {
    if ((!frame._hasBrowserBinding &&
            !await frame.transport.hasPendingPairing()) ||
        !pageIsCurrent()) {
      return false;
    }
    try {
      await frame._connect(
        candidate.id,
        mode: BleConnectMode.nearbyPairing,
        resumeOnly: true,
      );
      return true;
    } on FramePairingFailure catch (failure) {
      if (failure == FramePairingFailure.confirmationRequired) return false;
      rethrow;
    }
  }

  @override
  Future<void> pair(PairingCandidate candidate) {
    final code = candidate.confirmationCode;
    if (code == null || !RegExp(r'^[0-9]{6}$').hasMatch(code)) {
      throw FramePairingFailure.invalidConfirmationCode;
    }
    return frame._connect(
      candidate.id,
      confirmationCode: code,
      mode: candidate.fromQrCode
          ? BleConnectMode.qrPairing
          : BleConnectMode.nearbyPairing,
    );
  }
}
