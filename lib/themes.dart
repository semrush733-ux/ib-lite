import 'package:flutter/material.dart';

/// The colour sets the customer can choose in Settings › Theme. Each one gives the four colours
/// that carry the look: background, panels, cards and the accent. The choice is read when the
/// app starts, so a change applies after the app is opened again.
class AppThemes {
  static int index = 0;

  static const names = ['Red', 'Blue', 'Green', 'Purple', 'Orange', 'Black'];

  // bg, panel, card, accent
  static const _sets = <List<int>>[
    [0xFF0E0A0B, 0xFF181214, 0xFF231A1C, 0xFFE3262F], // Red (the original look)
    [0xFF080C14, 0xFF101722, 0xFF182233, 0xFF2F80ED], // Blue
    [0xFF080F0B, 0xFF101A14, 0xFF18271E, 0xFF22A559], // Green
    [0xFF0D0912, 0xFF16101E, 0xFF21182E, 0xFF9B5DE5], // Purple
    [0xFF100C07, 0xFF1B150E, 0xFF271E14, 0xFFF08A24], // Orange
    [0xFF000000, 0xFF0B0B0C, 0xFF151516, 0xFFE3262F], // Black (for OLED screens)
  ];

  static int _at(int slot) => _sets[index.clamp(0, _sets.length - 1)][slot];

  static Color get accent => Color(_at(3));

  /// The three colours of a home tile (top to bottom), lit or not, built from the accent.
  static List<Color> tile(bool focused, [Color? tint]) {
    final a = tint ?? accent;
    if (focused) {
      return [
        Color.lerp(a, Colors.white, 0.12)!,
        a.withValues(alpha: 0.85),
        const Color(0xFF707078).withValues(alpha: 0.7),
      ];
    }
    return [
      Color.lerp(a, Colors.black, 0.22)!.withValues(alpha: 0.85),
      Color.lerp(a, Colors.black, 0.5)!.withValues(alpha: 0.7),
      const Color(0xFF505058).withValues(alpha: 0.6),
    ];
  }
}

/// A colour that is read from the chosen theme every time it is used. It can stand wherever a
/// constant colour stood, so the screens did not have to change.
class ThemedColor extends Color {
  const ThemedColor(this.slot) : super(0xFF000000);
  final int slot;

  int get _v => AppThemes._at(slot);

  @override
  double get a => ((_v >> 24) & 0xFF) / 255.0;
  @override
  double get r => ((_v >> 16) & 0xFF) / 255.0;
  @override
  double get g => ((_v >> 8) & 0xFF) / 255.0;
  @override
  double get b => (_v & 0xFF) / 255.0;
}
