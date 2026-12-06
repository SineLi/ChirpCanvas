import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'frame_location.dart';

Future<FrameLocation> readWebPhoneLocation() async {
  if (!web.window.isSecureContext) {
    throw FrameLocationLookupFailure.insecureContext;
  }

  final position = Completer<web.GeolocationPosition>();
  try {
    web.window.navigator.geolocation.getCurrentPosition(
      ((web.GeolocationPosition value) => position.complete(value)).toJS,
      ((web.GeolocationPositionError error) {
        position.completeError(switch (error.code) {
          1 => FrameLocationLookupFailure.denied,
          3 => FrameLocationLookupFailure.timeout,
          _ => FrameLocationLookupFailure.unavailable,
        });
      }).toJS,
      web.PositionOptions(enableHighAccuracy: false, timeout: 15000),
    );
  } catch (_) {
    throw FrameLocationLookupFailure.unavailable;
  }

  final coordinates = (await position.future).coords;
  return FrameLocation.phone(
    coordinates.latitude,
    coordinates.longitude,
    DateTime.now().timeZoneOffset,
  );
}
