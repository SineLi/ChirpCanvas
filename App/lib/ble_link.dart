import 'dart:async';

import 'package:flutter/foundation.dart';

import 'android_ble_wire.dart';
import 'frame_pairing.dart';

typedef BleLinkEvent = ({int link, Uint8List? bytes});

enum BleConnectMode { restore, reconnect, nearbyPairing, qrPairing, rediscover }

abstract class BleGattTransport {
  bool get usesDeviceChooser => false;
  bool get canRediscover => false;
  Stream<BleLinkEvent> get events;
  Future<List<PairingCandidate>> scan();
  Future<Uint8List> owner();
  Future<String?> boundAddress();
  Future<void> rememberAddress(String address);
  Future<int> connect(String address, {bool allowDeviceChooser = false});

  /// 启动时仅使用已有授权，禁止弹出权限请求或设备选择器。
  Future<int> restoreConnection(String address) => connect(address);
  Future<int> connectForPairing(String address, {required bool fromQrCode}) =>
      connect(address);
  Future<int> rediscover(String address) => connect(address);
  Future<String?> bindingIdentity(String address) async => null;
  Future<String> stagePairing(String? identity) async =>
      throw FramePairingFailure.connectionFailed;
  Future<void> discardPairing(String? identity) async {}
  Future<bool> hasPendingPairing() async => false;
  Future<String?> pendingPairing(String? identity) async => null;
  Future<void> commitPairing(String address, String? identity) =>
      rememberAddress(address);
  Future<void> rememberConnectionMapping(
    String address,
    String? identity,
  ) async {}
  Future<void> cancelScan() async {}
  Future<void> disconnect();
  Future<void> write(Uint8List bytes);
}

class BleLink {
  BleLink(this.transport, this.onDisconnected) {
    _subscription = transport.events.listen(
      _onEvent,
      onError: (Object _) {
        _connectEpoch++;
        _closedLinks.clear();
        _release();
      },
    );
  }

  static const _requestTimeout = Duration(seconds: 10);

  final BleGattTransport transport;
  final VoidCallback onDisconnected;
  final _decoder = BleSerialFrameDecoder();
  final _closedLinks = <int>{};
  late final StreamSubscription<BleLinkEvent> _subscription;
  Future<void> _queue = Future<void>.value();
  ({int sequence, Completer<Uint8List> reply})? _flight;
  int _sequence = 0;
  int _requestId = 0;
  int _connectEpoch = 0;
  int? _linkId;
  bool _disposed = false;

  bool get isConnected => _linkId != null;

  Future<List<PairingCandidate>> scan() => transport.scan();

  Future<Uint8List> owner() async {
    final owner = await transport.owner();
    if (owner.length != 16) {
      throw FramePairingFailure.connectionFailed;
    }
    return owner;
  }

  Future<String?> boundAddress() => transport.boundAddress();

  Future<void> rememberAddress(String address) =>
      transport.rememberAddress(address);

  Future<void> connect(
    String address, {
    bool allowDeviceChooser = false,
    BleConnectMode mode = BleConnectMode.reconnect,
  }) async {
    if (isConnected) await disconnect();
    final epoch = ++_connectEpoch;
    if (_disposed) throw FramePairingFailure.connectionFailed;
    _closedLinks.clear();
    final link = await switch (mode) {
      BleConnectMode.restore => transport.restoreConnection(address),
      BleConnectMode.reconnect => transport.connect(
        address,
        allowDeviceChooser: allowDeviceChooser,
      ),
      BleConnectMode.nearbyPairing ||
      BleConnectMode.qrPairing => transport.connectForPairing(
        address,
        fromQrCode: mode == BleConnectMode.qrPairing,
      ),
      BleConnectMode.rediscover => transport.rediscover(address),
    };
    if (_disposed || epoch != _connectEpoch || _closedLinks.remove(link)) {
      _closedLinks.clear();
      if (_disposed || epoch == _connectEpoch) {
        try {
          await transport.disconnect();
        } catch (_) {}
      }
      throw FramePairingFailure.connectionFailed;
    }
    _closedLinks.clear();
    _decoder.reset();
    _linkId = link;
  }

  Future<void> disconnect() async {
    _connectEpoch++;
    _closedLinks.clear();
    _release();
    await transport.disconnect();
  }

  Future<Uint8List> request(
    int type, {
    Uint8List? body,
    Duration timeout = _requestTimeout,
  }) async {
    _requestId = (_requestId + 1) & 0xffff;
    final request = Uint8List.fromList([
      _requestId & 0xff,
      _requestId >> 8,
      type,
      0,
      if (body != null) ...body,
    ]);
    final reply = await exchange(request, timeout: timeout);
    if (reply[3] != 0) throw BleDeviceFailure(reply[3]);
    return Uint8List.sublistView(reply, 4);
  }

  Future<Uint8List> exchange(
    Uint8List request, {
    Duration timeout = _requestTimeout,
  }) {
    final session = _linkId;
    if (session == null || request.length < 4) {
      return Future.error(FramePairingFailure.connectionFailed);
    }
    final next = _queue.then((_) => _exchangeOnLink(session, request, timeout));
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<Uint8List> _exchangeOnLink(
    int session,
    Uint8List request,
    Duration timeout,
  ) async {
    if (_linkId != session) throw FramePairingFailure.connectionFailed;
    _sequence = (_sequence + 1) & 0xffff;
    final serialized = BleSerialFrame(_sequence, request).encode();
    final ack = Completer<Uint8List>();
    _flight = (sequence: _sequence, reply: ack);
    try {
      final results = await Future.wait<Uint8List?>([
        ack.future,
        transport.write(serialized).then((_) => null),
      ], eagerError: true).timeout(timeout);
      if (_linkId != session) throw FramePairingFailure.connectionFailed;
      final response = results.first!;
      if (response.length < 4 ||
          response[0] != request[0] ||
          response[1] != request[1] ||
          response[2] != request[2]) {
        throw const FormatException('相框响应与请求不匹配');
      }
      final id = response[0] | (response[1] << 8);
      debugPrint(
        'ChirpBLE response request=$id type=${response[2]} status=${response[3]}',
      );
      return response;
    } catch (error) {
      debugPrint('ChirpBLE exchange failed: ${error.runtimeType}');
      if (_linkId == session) {
        // Any partially transmitted request must end with this link.
        try {
          await disconnect();
        } catch (_) {
          // The failed exchange remains the caller's error.
        }
      }
      rethrow;
    } finally {
      if (_flight?.reply == ack) _flight = null;
    }
  }

  void _onEvent(BleLinkEvent event) {
    final bytes = event.bytes;
    if (bytes == null) {
      if (event.link == _linkId) {
        _release();
      } else {
        // 保留 connect() 尚未赋值 _linkId 前到达的极早断链信号。
        _closedLinks.add(event.link);
      }
      return;
    }
    if (event.link != _linkId) return;
    for (final frame in _decoder.add(bytes)) {
      final flight = _flight;
      if (flight != null &&
          frame.sequence == flight.sequence &&
          !flight.reply.isCompleted) {
        flight.reply.complete(frame.message);
      }
    }
  }

  void _release() {
    if (_linkId == null) return;
    _linkId = null;
    _decoder.reset();
    final reply = _flight?.reply;
    if (reply != null && !reply.isCompleted) {
      reply.completeError(FramePairingFailure.connectionFailed);
    }
    if (!_disposed) onDisconnected();
  }

  void dispose() {
    _disposed = true;
    _connectEpoch++;
    _closedLinks.clear();
    unawaited(_subscription.cancel());
    unawaited(disconnect().catchError((Object _) {}));
  }
}

class BleDeviceFailure implements Exception {
  const BleDeviceFailure(this.status);

  final int status;
}
