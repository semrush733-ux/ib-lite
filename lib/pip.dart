import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Picture-in-Picture (Android phones and TVs that offer it): the video keeps playing in a small
/// window while the viewer uses another app. The player arms it; Home then shrinks the video.
class Pip {
  static const _ch = MethodChannel('b1g/pip');
  static bool _ready = false;

  /// True while the screen is a small window (the player hides its controls then).
  static final ValueNotifier<bool> active = ValueNotifier(false);
  static bool? _supported;

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static void init() {
    if (_ready || !_android) return;
    _ready = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'pip') active.value = call.arguments == true;
    });
  }

  static Future<bool> supported() async {
    if (!_android) return false;
    init();
    if (_supported != null) return _supported!;
    try {
      _supported = await _ch.invokeMethod<bool>('supported') ?? false;
    } catch (_) {
      _supported = false;
    }
    return _supported!;
  }

  /// While the player is open: Home turns the video into a small window.
  static Future<void> arm(bool on) async {
    if (!_android) return;
    init();
    try {
      await _ch.invokeMethod<void>('arm', on);
    } catch (_) {}
  }

  static Future<bool> enter() async {
    if (!_android) return false;
    init();
    try {
      return await _ch.invokeMethod<bool>('enter') ?? false;
    } catch (_) {
      return false;
    }
  }
}
