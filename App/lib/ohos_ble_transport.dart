import 'package:flutter/services.dart';

import 'ble_link.dart';
import 'frame_pairing.dart';

const ohosBleMethods = MethodChannel('chirpcanvas/ohos_ble');
const ohosBleEvents = EventChannel('chirpcanvas/ohos_ble_events');

class OhosBleTransport extends BleGattTransport {
  @override
  Stream<BleLinkEvent> get events async* {
    await for (final event in ohosBleEvents.receiveBroadcastStream()) {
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
      return await ohosBleMethods.invokeMethod<T>(name, args);
    } on PlatformException catch (error) {
      throw switch (error.code) {
        'permissionDenied' => FramePairingFailure.permissionDenied,
        'bluetoothOff' => FramePairingFailure.bluetoothOff,
        'notFound' => FramePairingFailure.noRadioDevices,
        _ => FramePairingFailure.connectionFailed,
      };
    } on MissingPluginException {
      throw FramePairingFailure.connectionFailed;
    }
  }
}
