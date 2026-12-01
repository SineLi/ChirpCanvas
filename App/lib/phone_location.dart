import 'package:flutter/services.dart';

import 'frame_location.dart';

const _channel = MethodChannel('chirpcanvas/phone_location');

Future<String?> readAndroidSavedLocation() =>
    _channel.invokeMethod<String>('readSavedLocation');

Future<void> writeAndroidSavedLocation(String? id) =>
    _channel.invokeMethod<void>('writeSavedLocation', id);

/// 单次读取 Android 提供的 WGS84 位置。固定偏移取定位时手机的系统时区，随坐标写入相框。
Future<FrameLocation> readAndroidPhoneLocation() async {
  try {
    final result = await _channel.invokeMapMethod<String, num>(
      'readCurrentLocation',
    );
    final latitude = result?['latitude'];
    final longitude = result?['longitude'];
    if (latitude == null || longitude == null) {
      throw FrameLocationLookupFailure.unavailable;
    }
    return FrameLocation.phone(
      latitude.toDouble(),
      longitude.toDouble(),
      DateTime.now().timeZoneOffset,
    );
  } on PlatformException catch (error) {
    throw switch (error.code) {
      'denied' => FrameLocationLookupFailure.denied,
      'timeout' => FrameLocationLookupFailure.timeout,
      _ => FrameLocationLookupFailure.unavailable,
    };
  } on MissingPluginException {
    throw FrameLocationLookupFailure.unavailable;
  }
}
