import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'android_ble_wire.dart';
import 'frame_pairing.dart';

class AndroidBleLink {
  AndroidBleLink(this.onDisconnected) {
    _subscription = _events.receiveBroadcastStream().listen(
      _onEvent,
      onError: (Object _) => _release(),
    );
  }

  static const _methods = MethodChannel('chirpcanvas/android_ble');
  static const _events = EventChannel('chirpcanvas/android_ble_events');
  final VoidCallback onDisconnected;
  final _decoder = BleSerialFrameDecoder();
  late final StreamSubscription<dynamic> _subscription;
  Future<void> _queue = Future<void>.value();
  ({int sequence, Completer<Uint8List> reply})? _flight;
  int _sequence = 0;
  int _requestId = 0;
  int? _linkId;
  bool _disposed = false;

  bool get isConnected => _linkId != null;

  Future<List<PairingCandidate>> scan() async {
    try {
      final devices = await _methods.invokeListMethod<Map<Object?, Object?>>(
        'scan',
      );
      if (devices == null || devices.isEmpty) {
        throw FramePairingFailure.noRadioDevices;
      }
      return [
        for (final device in devices)
          if (device case {
            'address': final String address,
            'name': final String name,
          })
            PairingCandidate(address, name, subtitle: address),
      ];
    } on PlatformException catch (error) {
      throw _pairingFailure(error);
    }
  }

  Future<Uint8List> owner() async {
    final owner = await _methods.invokeMethod<Uint8List>('owner');
    if (owner == null || owner.length != 16) {
      throw FramePairingFailure.connectionFailed;
    }
    return owner;
  }

  Future<String?> boundAddress() =>
      _methods.invokeMethod<String>('boundAddress');

  Future<void> rememberAddress(String address) =>
      _methods.invokeMethod<void>('rememberAddress', address);

  Future<void> connect(String address) async {
    try {
      if (isConnected) await disconnect();
      final link = await _methods.invokeMethod<int>('connect', address);
      if (_disposed || link == null) throw FramePairingFailure.connectionFailed;
      _decoder.reset();
      _linkId = link;
    } on PlatformException catch (error) {
      throw _pairingFailure(error);
    }
  }

  Future<void> disconnect() async {
    _release();
    await _methods.invokeMethod<void>('disconnect');
  }

  Future<Uint8List> request(int type, [Uint8List? body]) async {
    _requestId = (_requestId + 1) & 0xffff;
    final request = Uint8List.fromList([
      _requestId & 0xff,
      _requestId >> 8,
      type,
      0,
      if (body != null) ...body,
    ]);
    final reply = await exchange(request);
    if (reply[3] != 0) throw AndroidDeviceFailure(reply[3]);
    return Uint8List.sublistView(reply, 4);
  }

  Future<Uint8List> exchange(Uint8List request) {
    final session = _linkId;
    if (session == null || request.length < 4) {
      return Future.error(FramePairingFailure.connectionFailed);
    }
    final next = _queue.then((_) => _exchangeOnLink(session, request));
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<Uint8List> _exchangeOnLink(int session, Uint8List request) async {
    if (_linkId != session) throw FramePairingFailure.connectionFailed;
    _sequence = (_sequence + 1) & 0xffff;
    final serialized = BleSerialFrame(_sequence, request).encode();
    final ack = Completer<Uint8List>();
    _flight = (sequence: _sequence, reply: ack);
    try {
      final results = await Future.wait<Uint8List?>([
        ack.future.timeout(const Duration(seconds: 10)),
        _methods.invokeMethod<void>('write', serialized).then((_) => null),
      ], eagerError: true);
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
    } catch (_) {
      if (_linkId == session) {
        // Any partially transmitted request must end with this link.
        try {
          await disconnect();
        } on PlatformException {
          // The failed exchange remains the caller's error.
        }
      }
      rethrow;
    } finally {
      if (_flight?.reply == ack) _flight = null;
    }
  }

  void _onEvent(Object? event) {
    if (event case [
      final int link,
      final Object? payload,
    ] when link == _linkId) {
      if (payload == null) {
        _release();
      } else if (payload is Uint8List) {
        for (final frame in _decoder.add(payload)) {
          final flight = _flight;
          if (flight != null &&
              frame.sequence == flight.sequence &&
              !flight.reply.isCompleted) {
            flight.reply.complete(frame.message);
          }
        }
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
    unawaited(_subscription.cancel());
    unawaited(disconnect().catchError((Object _) {}));
  }

  static FramePairingFailure _pairingFailure(PlatformException error) =>
      switch (error.code) {
        'permissionDenied' => FramePairingFailure.permissionDenied,
        'bluetoothOff' => FramePairingFailure.bluetoothOff,
        'notFound' => FramePairingFailure.noRadioDevices,
        _ => FramePairingFailure.connectionFailed,
      };
}

class AndroidDeviceFailure implements Exception {
  const AndroidDeviceFailure(this.status);

  final int status;
}
