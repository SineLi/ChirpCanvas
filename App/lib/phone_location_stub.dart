import 'frame_location.dart';

Future<FrameLocation> readWebPhoneLocation() async =>
    throw FrameLocationLookupFailure.unavailable;
