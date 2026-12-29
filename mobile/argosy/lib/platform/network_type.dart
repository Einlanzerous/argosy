import 'dart:io';

import 'package:argosy_api/api.dart';
import 'package:flutter/services.dart';

/// The kind of connection the device is on, and nothing finer (ARGY-331).
///
/// A stall on weak cellular reads the same as one on home Wi-Fi unless the
/// report says which it was. Only the transport class crosses the channel: no
/// SSID, carrier, IP address or location, so the only Android permission it
/// needs is `ACCESS_NETWORK_STATE`, a normal permission with no prompt.
class NetworkType {
  NetworkType._();

  static const _channel = MethodChannel('dev.dodson.argosy/capabilities');

  /// The current connection type. [PlaybackEventNetworkEnum.unknown] off
  /// Android, on any channel error, or when there is no active network.
  static Future<PlaybackEventNetworkEnum> current() async {
    if (!Platform.isAndroid) return PlaybackEventNetworkEnum.unknown;
    try {
      return parse(await _channel.invokeMethod<String>('networkType'));
    } on PlatformException {
      return PlaybackEventNetworkEnum.unknown;
    } on MissingPluginException {
      return PlaybackEventNetworkEnum.unknown;
    }
  }

  /// Maps the native answer to the API's enum; anything unexpected is unknown.
  static PlaybackEventNetworkEnum parse(String? raw) => switch (raw) {
    'wifi' => PlaybackEventNetworkEnum.wifi,
    'cellular' => PlaybackEventNetworkEnum.cellular,
    'other' => PlaybackEventNetworkEnum.other,
    _ => PlaybackEventNetworkEnum.unknown,
  };
}
