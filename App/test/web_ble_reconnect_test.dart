@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:chirpcanvas/frame_pairing.dart';
import 'package:chirpcanvas/web_bluetooth_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

@JS('Object.defineProperty')
external void _defineProperty(
  JSObject target,
  JSString key,
  JSObject descriptor,
);

void main() {
  test(
    'the chooser cannot substitute another GATT device for a saved ID',
    () async {
      final navigator = web.window.navigator;
      final bluetooth = JSObject();
      var chooserCalls = 0;
      var gattReads = 0;
      bluetooth['requestDevice'] = ((JSObject options) {
        chooserCalls++;
        final device = JSObject();
        device['id'] = (chooserCalls == 1 ? 'other' : 'saved').toJS;
        _defineProperty(
          device,
          'gatt'.toJS,
          JSObject()
            ..['get'] = (() {
              gattReads++;
              return null;
            }).toJS,
        );
        return Future.value(device).toJS;
      }).toJS;
      _defineProperty(
        navigator,
        'bluetooth'.toJS,
        JSObject()
          ..['value'] = bluetooth
          ..['configurable'] = true.toJS,
      );
      addTearDown(() => navigator.delete('bluetooth'.toJS));

      final transport = createWebBleTransport(null);
      await expectLater(
        transport.connect('saved', allowDeviceChooser: true),
        throwsA(FramePairingFailure.differentBrowserDevice),
      );
      expect(gattReads, 0);
      // Selecting the right device must invoke the chooser again. Its mock
      // deliberately has no server, so the connection ends at the GATT read.
      await expectLater(
        transport.connect('saved', allowDeviceChooser: true),
        throwsA(FramePairingFailure.connectionFailed),
      );
      expect(chooserCalls, 2);
      expect(gattReads, 1);
    },
  );
}
