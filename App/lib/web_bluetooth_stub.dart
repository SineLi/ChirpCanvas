import 'package:shared_preferences/shared_preferences.dart';

import 'ble_link.dart';

Future<String?> selectBrowserFrame() async =>
    throw UnsupportedError('Web Bluetooth requires a supported browser.');

BleGattTransport createWebBleTransport(SharedPreferences? preferences) =>
    throw UnsupportedError('Web Bluetooth requires a supported browser.');
