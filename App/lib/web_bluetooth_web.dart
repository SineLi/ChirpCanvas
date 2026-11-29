import 'dart:js_interop';

@JS('navigator.bluetooth')
external _Bluetooth? get _bluetooth;

extension type _Bluetooth(JSObject _) implements JSObject {
  external JSPromise<_Device> requestDevice(_Options options);
}

extension type _Options._(JSObject _) implements JSObject {
  external factory _Options({required JSArray<_DeviceFilter> filters});
}

extension type _DeviceFilter._(JSObject _) implements JSObject {
  external factory _DeviceFilter({required String namePrefix});
}

extension type _Device(JSObject _) implements JSObject {
  external String? get name;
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
