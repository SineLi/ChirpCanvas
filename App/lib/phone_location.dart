import 'package:flutter/services.dart';

import 'frame_location.dart';
import 'ohos_capabilities.dart';

export 'phone_location_stub.dart'
    if (dart.library.js_interop) 'phone_location_web.dart';

const _channel = MethodChannel('chirpcanvas/phone_location');
const _savedOffsetPrefix = 'offset:';

/// 清除坐标后，模拟相框仍需要在 App 重启时恢复固定 UTC 偏移。
String? encodeSavedPosition(FrameLocation? location, Duration? offset) =>
    location?.id ??
    (offset == null ? null : '$_savedOffsetPrefix${offset.inMinutes}');

Duration? decodeSavedOffset(String? saved) {
  if (saved == null || !saved.startsWith(_savedOffsetPrefix)) return null;
  final minutes = int.tryParse(saved.substring(_savedOffsetPrefix.length));
  if (minutes == null || minutes.abs() > 14 * 60) return null;
  return Duration(minutes: minutes);
}

Future<String?> readAndroidSavedLocation() =>
    _channel.invokeMethod<String>('readSavedLocation');

Future<void> writeAndroidSavedLocation(String? id) =>
    _channel.invokeMethod<void>('writeSavedLocation', id);

/// 单次读取 Android 提供的 WGS84 位置。固定偏移取定位时手机的系统时区，随坐标写入相框。
Future<FrameLocation> readAndroidPhoneLocation() => _readPosition(_channel);

Future<FrameLocation> readOhosPhoneLocation() =>
    _readPosition(ohosCapabilities);

Future<FrameLocation> _readPosition(MethodChannel channel) async {
  try {
    final result = await channel.invokeMapMethod<String, num>(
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
      'busy' => FrameLocationLookupFailure.busy,
      'timeout' => FrameLocationLookupFailure.timeout,
      _ => FrameLocationLookupFailure.unavailable,
    };
  } on MissingPluginException {
    throw FrameLocationLookupFailure.unavailable;
  }
}
