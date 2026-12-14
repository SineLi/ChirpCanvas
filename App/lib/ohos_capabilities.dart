import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool get isOhos => !kIsWeb && defaultTargetPlatform == TargetPlatform.ohos;

const ohosCapabilities = MethodChannel('chirpcanvas/ohos_capabilities');
const ohosPrivacyEvents = EventChannel('chirpcanvas/ohos_privacy_events');
