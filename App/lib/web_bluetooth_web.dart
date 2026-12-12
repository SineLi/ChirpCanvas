import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ble_link.dart';
import 'frame_pairing.dart';

const _serviceUuid = '0000fff0-0000-1000-8000-00805f9b34fb';
const _notifyUuid = '0000fff1-0000-1000-8000-00805f9b34fb';
const _writeUuid = '0000fff2-0000-1000-8000-00805f9b34fb';

@JS('navigator.bluetooth')
external _Bluetooth? get _bluetooth;

extension type _Bluetooth(JSObject _) implements JSObject {
  external JSPromise<_Device> requestDevice(_Options options);
  external JSPromise<JSArray<_Device>> getDevices();
  @JS('getDevices')
  external JSFunction? get getDevicesFunction;
}

extension type _Options._(JSObject _) implements JSObject {
  external factory _Options({
    required JSArray<_DeviceFilter> filters,
    JSArray<JSString>? optionalServices,
  });
}

extension type _DeviceFilter._(JSObject _) implements JSObject {
  external factory _DeviceFilter({required String namePrefix});
}

extension type _Device(JSObject _) implements JSObject {
  external String get id;
  external String? get name;
  external _GattServer? get gatt;
  external void addEventListener(String type, JSFunction listener);
  external void removeEventListener(String type, JSFunction listener);
}

extension type _GattServer(JSObject _) implements JSObject {
  external JSPromise<_GattServer> connect();
  external void disconnect();
  external JSPromise<_GattService> getPrimaryService(String uuid);
}

extension type _GattService(JSObject _) implements JSObject {
  external JSPromise<_GattCharacteristic> getCharacteristic(String uuid);
}

extension type _GattCharacteristic(JSObject _) implements JSObject {
  external JSDataView? get value;
  external JSPromise<_GattCharacteristic> startNotifications();
  external JSPromise<JSAny?> writeValueWithResponse(JSUint8Array bytes);
  external void addEventListener(String type, JSFunction listener);
  external void removeEventListener(String type, JSFunction listener);
}

extension type _NamedError(JSObject _) implements JSObject {
  external String? get name;
}

String? _errorName(Object error) {
  if (error is Exception || error is Error) return null;
  final jsError = error.jsify();
  if (jsError != null && jsError.isA<JSObject>()) {
    return (jsError as _NamedError).name;
  }
  return null;
}

Future<String?> selectBrowserFrame() async {
  final bluetooth = _bluetooth;
  if (bluetooth == null) {
    throw UnsupportedError(
      'Web Bluetooth requires a secure, supported browser.',
    );
  }
  // Invoke the browser API synchronously within the button's user gesture.
  // The prototype uses an advertised name prefix until firmware defines GATT.
  final request = bluetooth.requestDevice(
    _Options(filters: [_DeviceFilter(namePrefix: 'ChirpCanvas')].toJS),
  );
  try {
    final device = await request.toDart;
    return device.name ?? 'ChirpCanvas';
  } catch (error) {
    final name = _errorName(error);
    final text = error.toString();
    // Chrome uses NotFoundError for a dismissed chooser or no selected device.
    if (name == 'NotFoundError' || text.contains('NotFoundError')) return null;
    if (name == 'SecurityError' || text.contains('SecurityError')) {
      throw UnsupportedError(
        'Web Bluetooth requires a secure, supported browser.',
      );
    }
    rethrow;
  }
}

BleGattTransport createWebBleTransport(SharedPreferences? preferences) =>
    _WebBleTransport(preferences);

class _WebBleTransport extends BleGattTransport {
  _WebBleTransport(this._preferences);

  static const _ownerKey = 'web_ble_owner';
  static const _addressKey = 'web_ble_device';
  static const _pendingKey = 'web_ble_pending_device';
  static const _connectionTimeout = Duration(seconds: 12);
  static const _disconnected = 'gattserverdisconnected';
  static const _valueChanged = 'characteristicvaluechanged';
  static const _chunkSize = 20;

  final SharedPreferences? _preferences;
  final _events = StreamController<BleLinkEvent>.broadcast();
  final _devices = <String, _Device>{};
  _Device? _device;
  _GattServer? _gatt;
  _GattCharacteristic? _input;
  _GattCharacteristic? _output;
  JSFunction? _disconnectListener;
  JSFunction? _notificationListener;
  int _link = 0;

  @override
  bool get usesDeviceChooser => true;

  @override
  Stream<BleLinkEvent> get events => _events.stream;

  Future<_Device> _requestDevice(_Bluetooth bluetooth) => bluetooth
      .requestDevice(
        _Options(
          filters: [
            _DeviceFilter(namePrefix: 'E104-BT5005A'),
            _DeviceFilter(namePrefix: 'ChirpCanvas'),
          ].toJS,
          optionalServices: [_serviceUuid.toJS].toJS,
        ),
      )
      .toDart;

  @override
  Future<List<PairingCandidate>> scan() async {
    final bluetooth = _bluetooth;
    if (bluetooth == null) throw FramePairingFailure.unsupported;
    // Run requestDevice before any await so Chrome receives the click gesture.
    try {
      final device = await _requestDevice(bluetooth);
      _devices[device.id] = device;
      return [PairingCandidate(device.id, device.name ?? 'ChirpCanvas')];
    } catch (error) {
      if (_isError(error, 'NotFoundError')) return [];
      if (_isError(error, 'SecurityError')) {
        throw FramePairingFailure.unsupported;
      }
      if (_isError(error, 'NotAllowedError')) {
        throw FramePairingFailure.permissionDenied;
      }
      throw FramePairingFailure.connectionFailed;
    }
  }

  static bool _isError(Object error, String name) =>
      error.toString().contains(name) || _errorName(error) == name;

  @override
  Future<Uint8List> owner() async {
    final prefs = _preferences;
    if (prefs == null) throw FramePairingFailure.connectionFailed;
    final encoded = prefs.getString(_ownerKey);
    if (encoded != null) {
      try {
        final saved = base64Url.decode(encoded);
        if (saved.length == 16 && saved.any((value) => value != 0)) {
          return saved;
        }
      } catch (_) {}
      throw FramePairingFailure.authorizationFailed;
    }
    final random = Random.secure();
    final created = Uint8List(16);
    do {
      for (var i = 0; i < created.length; i++) {
        created[i] = random.nextInt(256);
      }
    } while (created.every((value) => value == 0));
    if (!await prefs.setString(_ownerKey, base64Url.encode(created))) {
      throw FramePairingFailure.connectionFailed;
    }
    return created;
  }

  @override
  Future<String?> boundAddress() async => _preferences?.getString(_addressKey);

  @override
  Future<String> stagePairing(String? identity) async {
    if (identity == null || identity.isEmpty) {
      throw FramePairingFailure.connectionFailed;
    }
    await _save(_pendingKey, identity);
    return identity;
  }

  @override
  Future<String?> pendingPairing(String? identity) async =>
      _preferences?.getString(_pendingKey) == identity ? identity : null;

  @override
  Future<void> discardPairing(String? identity) async {
    if (identity != null && await pendingPairing(identity) != null) {
      await _preferences!.remove(_pendingKey);
    }
  }

  @override
  Future<void> commitPairing(String address, String? identity) async {
    await rememberAddress(address);
    // The saved address is authoritative even if cleanup fails.
    try {
      await discardPairing(identity);
    } catch (_) {}
  }

  @override
  Future<void> rememberAddress(String address) => _save(_addressKey, address);

  Future<void> _save(String key, String value) async {
    final prefs = _preferences;
    if (prefs == null) throw FramePairingFailure.connectionFailed;
    try {
      if (await prefs.setString(key, value)) return;
    } catch (_) {
      // setString updates the in-memory cache before writing browser storage.
    }
    await prefs.reload();
    throw FramePairingFailure.connectionFailed;
  }

  Future<_Device> _findDevice(
    String address, {
    required bool allowDeviceChooser,
  }) async {
    if (_devices[address] case final device?) return device;
    final bluetooth = _bluetooth;
    if (bluetooth == null) throw FramePairingFailure.unsupported;
    if (bluetooth.getDevicesFunction != null) {
      try {
        final permitted = await bluetooth.getDevices().toDart.timeout(
          allowDeviceChooser ? const Duration(seconds: 1) : _connectionTimeout,
        );
        for (final device in permitted.toDart) {
          if (device.id == address) return _devices[address] = device;
        }
      } catch (_) {
        if (!allowDeviceChooser) throw FramePairingFailure.noRadioDevices;
      }
    }
    if (allowDeviceChooser) {
      try {
        final device = await _requestDevice(bluetooth);
        if (device.id != address) {
          throw FramePairingFailure.differentBrowserDevice;
        }
        return _devices[address] = device;
      } on FramePairingFailure {
        rethrow;
      } catch (error) {
        if (_isError(error, 'NotFoundError')) {
          throw FramePairingFailure.selectionCanceled;
        }
        if (_isError(error, 'SecurityError')) {
          throw FramePairingFailure.unsupported;
        }
        if (_isError(error, 'NotAllowedError')) {
          throw FramePairingFailure.permissionDenied;
        }
        throw FramePairingFailure.connectionFailed;
      }
    }
    throw FramePairingFailure.noRadioDevices;
  }

  @override
  Future<int> connect(String address, {bool allowDeviceChooser = false}) async {
    final link = ++_link;
    final device = await _findDevice(
      address,
      allowDeviceChooser: allowDeviceChooser,
    );
    if (link != _link) throw FramePairingFailure.connectionFailed;
    final gatt = device.gatt;
    if (gatt == null) throw FramePairingFailure.connectionFailed;
    _device = device;
    _gatt = gatt;
    final onDisconnect = ((JSObject _) {
      if (link != _link) return;
      _clearConnection();
      _events.add((link: link, bytes: null));
    }).toJS;
    _disconnectListener = onDisconnect;
    device.addEventListener(_disconnected, onDisconnect);
    try {
      await _subscribe(gatt, link).timeout(_connectionTimeout);
      _checkLink(link);
      return link;
    } catch (_) {
      if (link == _link) await disconnect();
      throw FramePairingFailure.connectionFailed;
    }
  }

  Future<void> _subscribe(_GattServer gatt, int link) async {
    await gatt.connect().toDart;
    _checkLink(link);
    final service = await gatt.getPrimaryService(_serviceUuid).toDart;
    final input = await service.getCharacteristic(_notifyUuid).toDart;
    final output = await service.getCharacteristic(_writeUuid).toDart;
    _checkLink(link);
    _input = input;
    _output = output;
    final onNotification = ((JSObject _) {
      if (link != _link) return;
      try {
        final data = input.value?.toDart;
        if (data != null) {
          final bytes = Uint8List.sublistView(data);
          debugPrint('ChirpBLE Web FFF1 notify ${bytes.length} bytes');
          _events.add((link: link, bytes: bytes));
        }
      } catch (error) {
        debugPrint(
          'ChirpBLE Web FFF1 notification error: ${error.runtimeType}',
        );
      }
    }).toJS;
    _notificationListener = onNotification;
    input.addEventListener(_valueChanged, onNotification);
    await input.startNotifications().toDart;
  }

  void _checkLink(int link) {
    if (link != _link || _gatt == null) {
      throw FramePairingFailure.connectionFailed;
    }
  }

  @override
  Future<void> write(Uint8List bytes) async {
    final link = _link;
    final output = _output;
    if (output == null) throw FramePairingFailure.connectionFailed;
    try {
      for (var offset = 0; offset < bytes.length; offset += _chunkSize) {
        _checkLink(link);
        final chunk = bytes.sublist(
          offset,
          min(offset + _chunkSize, bytes.length),
        );
        await output.writeValueWithResponse(chunk.toJS).toDart;
        debugPrint('ChirpBLE Web FFF2 wrote ${chunk.length} bytes');
      }
    } on FramePairingFailure {
      rethrow;
    } catch (_) {
      throw FramePairingFailure.connectionFailed;
    }
  }

  @override
  Future<void> disconnect() async {
    final gatt = _gatt;
    _clearConnection();
    gatt?.disconnect();
  }

  void _clearConnection() {
    _link++;
    if (_disconnectListener case final listener?) {
      _device?.removeEventListener(_disconnected, listener);
    }
    if (_notificationListener case final listener?) {
      _input?.removeEventListener(_valueChanged, listener);
    }
    _disconnectListener = null;
    _notificationListener = null;
    _device = null;
    _gatt = null;
    _input = null;
    _output = null;
  }
}
