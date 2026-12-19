import 'package:flutter/services.dart';

import 'ble_link.dart';
import 'frame_pairing.dart';

const ohosBleMethods = MethodChannel('chirpcanvas/ohos_ble');
const ohosBleEvents = EventChannel('chirpcanvas/ohos_ble_events');

class OhosBleTransport extends BleGattTransport {
  static Future<void> requestBluetoothPermission() =>
      _call<void>('requestBluetoothPermission');

  @override
  bool get canRediscover => true;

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
  Future<int> connectForPairing(
    String address, {
    required bool fromQrCode,
  }) async =>
      await _call<int>(fromQrCode ? 'connectQr' : 'connectNearby', address) ??
      (throw FramePairingFailure.connectionFailed);

  @override
  Future<int> rediscover(String address) async =>
      await _call<int>('rediscover', address) ??
      (throw FramePairingFailure.boundFrameNotVerified);

  @override
  Future<String?> bindingIdentity(String address) =>
      _call<String>('bindingIdentity', address);

  @override
  Future<String> stagePairing(String? identity) async =>
      await _call<String>('stagePairing', identity) ??
      (throw FramePairingFailure.connectionFailed);

  @override
  Future<void> discardPairing(String? identity) =>
      _call<void>('discardPairing', identity);

  @override
  Future<bool> hasPendingPairing() async =>
      await _call<bool>('hasPendingPairing') ?? false;

  @override
  Future<String?> pendingPairing(String? identity) =>
      _call<String>('pendingPairing', identity);

  @override
  Future<void> commitPairing(String address, String? identity) =>
      _call<void>('commitPairing', [address, identity]);

  @override
  Future<void> rememberConnectionMapping(String address, String? identity) =>
      _call<void>('rememberConnectionMapping', [address, identity]);

  @override
  Future<void> cancelScan() async {
    try {
      await _call<void>('cancelScan');
    } on FramePairingFailure {
      // Native discovery also expires if the bridge has been torn down.
    }
  }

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
        'qrAddressUnavailable' => FramePairingFailure.qrAddressUnavailable,
        'identityUnverified' => FramePairingFailure.boundFrameNotVerified,
        'stopFailed' => FramePairingFailure.scanStopFailed,
        'cancelled' => FramePairingFailure.selectionCanceled,
        _ => FramePairingFailure.connectionFailed,
      };
    } on MissingPluginException {
      throw FramePairingFailure.connectionFailed;
    }
  }
}
