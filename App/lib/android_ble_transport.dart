import 'package:flutter/services.dart';

import 'ble_link.dart';
import 'frame_pairing.dart';

class AndroidBleTransport extends BleGattTransport {
  static const _methods = MethodChannel('chirpcanvas/android_ble');
  static const _events = EventChannel('chirpcanvas/android_ble_events');

  @override
  Stream<BleLinkEvent> get events async* {
    await for (final event in _events.receiveBroadcastStream()) {
      if (event case [final int link, final Uint8List? bytes]) {
        yield (link: link, bytes: bytes);
      }
    }
  }

  @override
  Future<List<PairingCandidate>> scan() async {
    final devices = await _call<List<Object?>>('scan');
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
  }

  @override
  Future<Uint8List> owner() async =>
      await _call<Uint8List>('owner') ??
      (throw FramePairingFailure.connectionFailed);

  @override
  Future<String?> boundAddress() => _call<String>('boundAddress');

  @override
  Future<void> rememberAddress(String address) =>
      _call<void>('rememberAddress', address);

  @override
  Future<int> restoreConnection(String address) async =>
      await _call<int>('restoreConnection', address) ??
      (throw FramePairingFailure.connectionFailed);

  @override
  Future<int> connect(
    String address, {
    bool allowDeviceChooser = false,
  }) async =>
      await _call<int>('connect', address) ??
      (throw FramePairingFailure.connectionFailed);

  @override
  Future<void> disconnect() => _call<void>('disconnect');

  @override
  Future<void> write(Uint8List bytes) => _call<void>('write', bytes);

  static Future<T?> _call<T>(String name, [Object? args]) async {
    try {
      return await _methods.invokeMethod<T>(name, args);
    } on PlatformException catch (error) {
      throw switch (error.code) {
        'permissionDenied' => FramePairingFailure.permissionDenied,
        'bluetoothOff' => FramePairingFailure.bluetoothOff,
        'notFound' => FramePairingFailure.noRadioDevices,
        _ => FramePairingFailure.connectionFailed,
      };
    }
  }
}
