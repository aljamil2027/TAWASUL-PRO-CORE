import 'package:flutter/services.dart';

/// Opens the Android application-details screen without sending any contact
/// data outside the device. The native channel is installed by the generated
/// Android bootstrap host; unsupported platforms simply report failure.
class AppSettingsLauncher {
  static const MethodChannel _channel = MethodChannel('com.tawasulpro/system');

  const AppSettingsLauncher._();

  static Future<bool> open() async {
    try {
      return await _channel.invokeMethod<bool>('openAppSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
