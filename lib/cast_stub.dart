/// Casting needs the device's network sockets: not available in a browser.
class CastDevice {
  const CastDevice(this.name, this.control, this.host);
  final String name;
  final String control;
  final String host;
}

class Cast {
  static bool get available => false;
  static CastDevice? current;
  static Future<List<CastDevice>> scan({Duration wait = const Duration(seconds: 4)}) async => const [];
  static Future<bool> play(CastDevice device, String url, String title) async => false;
  static Future<void> stop() async {}
}
