import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../config.dart';
import '../engine.dart';
import '../remote_brand.dart';

/// The start animation, made in code (no video): a thin light line opens the dark screen, closes
/// into a flash and the brand symbol (brand/icon.png) lands with a soft glow and one ring, a light
/// runs over it and the app name draws in. The startup sound (assets/intro_sound.mp3) is built
/// to the same timing. Shown once per app start, then [next]. Any key or tap skips it.
class IntroGate extends StatefulWidget {
  const IntroGate({super.key, required this.next});
  final Widget next;

  static bool _shown = false;

  @override
  State<IntroGate> createState() => _IntroGateState();
}

class _IntroGateState extends State<IntroGate> with SingleTickerProviderStateMixin {
  static const _length = Duration(milliseconds: 3800);

  late final AnimationController _c = AnimationController(vsync: this, duration: _length);
  bool _done = IntroGate._shown;
  ExoEngine? _sound;
  final FocusNode _focus = FocusNode(debugLabel: 'intro');

  @override
  void initState() {
    super.initState();
    IntroGate._shown = true;
    if (_done) return;
    // A video or picture set on the website replaces the built-in animation.
    if (RemoteBrand.introSource != null) return;
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _start();
  }

  Future<void> _start() async {
    // The sound starts together with the picture; without sound (web, or a problem) the
    // animation simply runs silently.
    if (ExoEngine.available) {
      try {
        final e = await ExoEngine.create(live: false).timeout(const Duration(milliseconds: 900));
        if (!mounted || _done) {
          e.dispose();
          return;
        }
        _sound = e;
        unawaited(e.open('asset:///flutter_assets/assets/intro_sound.mp3', Duration.zero));
      } catch (_) {}
    }
    if (mounted && !_done) _c.forward();
  }

  void _finish() {
    if (_done) return;
    final e = _sound;
    _sound = null;
    e?.dispose();
    if (mounted) setState(() => _done = true);
  }

  @override
  void dispose() {
    _c.dispose();
    _sound?.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.next;
    final custom = RemoteBrand.introSource;
    if (custom != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) _finish();
            return KeyEventResult.handled;
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _finish,
            child: _CustomIntro(
              source: custom,
              video: RemoteBrand.introType == 'video',
              seconds: RemoteBrand.introSeconds,
              onDone: _finish,
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: const Color(0xFF0B0506),
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent) _finish();
          return KeyEventResult.handled;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _finish,
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) => _LiteIntro(t: _c.value * _length.inMilliseconds / 1000),
          ),
        ),
      ),
    );
  }
}

/// The intro made by the owner (website -> Settings -> App look): a video plays to its end
/// (at most 15 s), a picture stays [seconds]. Any problem simply continues into the app.
class _CustomIntro extends StatefulWidget {
  const _CustomIntro({required this.source, required this.video, required this.seconds, required this.onDone});
  final String source;
  final bool video;
  final int seconds;
  final VoidCallback onDone;

  @override
  State<_CustomIntro> createState() => _CustomIntroState();
}

class _CustomIntroState extends State<_CustomIntro> {
  Player? _player;
  VideoController? _controller;
  Timer? _limit;
  StreamSubscription<bool>? _end;
  StreamSubscription<String>? _error;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    if (widget.video) {
      final p = Player();
      _player = p;
      _controller = VideoController(p);
      _end = p.stream.completed.listen((done) {
        if (done) widget.onDone();
      });
      _error = p.stream.error.listen((_) => widget.onDone());
      unawaited(p.open(Media(widget.source)));
      _limit = Timer(const Duration(seconds: 15), widget.onDone);
    } else {
      _limit = Timer(Duration(seconds: widget.seconds), widget.onDone);
    }
    // Soft fade in.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _limit?.cancel();
    _end?.cancel();
    _error?.cancel();
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    final c = _controller;
    if (c != null) {
      child = Video(controller: c, controls: NoVideoControls, fit: BoxFit.contain, fill: Colors.black);
    } else {
      final ImageProvider img =
          kIsWeb ? NetworkImage(widget.source) : FileImage(File(widget.source)) as ImageProvider;
      child = Image(
        image: img,
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) {
          WidgetsBinding.instance.addPostFrameCallback((_) => widget.onDone());
          return const SizedBox();
        },
      );
    }
    return AnimatedOpacity(opacity: _visible ? 1 : 0, duration: const Duration(milliseconds: 450), child: child);
  }
}

// ----------------------------------------------------------------------------------- drawing

double _clamp(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);
double _seg(double t, double a, double b) => _clamp((t - a) / (b - a));
double _outCubic(double x) => 1 - math.pow(1 - x, 3).toDouble();
double _outExpo(double x) => x >= 1 ? 1 : 1 - math.pow(2, -10 * x).toDouble();
double _inOutCubic(double x) => x < 0.5 ? 4 * x * x * x : 1 - math.pow(-2 * x + 2, 3).toDouble() / 2;

const _red = Color(0xFFE3262F);

/// The intro, in the order the startup sound plays it (see assets/intro_sound.mp3):
///   0.15 - 0.95  a thin light line opens across the dark screen while a rising tone builds
///   0.95         the line closes into a flash and the symbol lands (the impact of the sound)
///   0.95 - 2.30  a soft red glow and one thin ring spread out from the symbol
///   1.75 - 2.45  a light runs across the symbol (the shimmer of the sound)
///   1.95 - 2.85  the name draws in, its letters closing up from wide spacing
///   3.35 - 3.80  the picture fades out into the app
/// Calm on purpose: one movement at a time, no spinning, no particles.
class _LiteIntro extends StatelessWidget {
  const _LiteIntro({required this.t});
  final double t;

  @override
  Widget build(BuildContext context) {
    final name = (RemoteBrand.introName.isNotEmpty ? RemoteBrand.introName : kAppName).toUpperCase();
    final out = _seg(t, 3.35, 3.8);
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      final icon = h * 0.30;
      final cx = w / 2;
      final lift = -h * 0.045 * _inOutCubic(_seg(t, 1.85, 2.7));
      final iy = h * 0.5 + lift - h * 0.01;
      final land = _outExpo(_seg(t, 0.95, 1.9));
      final size = icon * (0.84 + 0.16 * land);
      final nameIn = _outCubic(_seg(t, 1.95, 2.85));
      final fs = h * 0.052;
      final spacing = fs * (0.55 - 0.35 * nameIn);
      final Widget symbol = RemoteBrand.symbol != null
          ? Image(
              image: RemoteBrand.symbol!,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const _FallbackMark())
          : Image.asset('assets/symbol.png', fit: BoxFit.contain, errorBuilder: (_, __, ___) => const _FallbackMark());
      return ColoredBox(
        color: const Color(0xFF08090A),
        child: Opacity(
          opacity: 1 - out,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: _StagePainter(t, Offset(cx, iy), icon)),
              Positioned(
                left: cx - size / 2,
                top: iy - size / 2,
                width: size,
                height: size,
                child: Opacity(
                  opacity: _seg(t, 0.95, 1.25),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      symbol,
                      // A light runs across the symbol once, inside its rounded shape.
                      Padding(
                        padding: EdgeInsets.all(size * 0.06),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(size * 0.22),
                          child: CustomPaint(painter: _ShinePainter(_seg(t, 1.75, 2.45))),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: iy + icon / 2 + h * 0.105 - fs + 14 * (1 - nameIn),
                child: Opacity(
                  opacity: nameIn,
                  child: Padding(
                    // The last letter carries spacing too: keep the name centred.
                    padding: EdgeInsets.only(left: spacing),
                    child: Text(
                      name,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: fs,
                        fontWeight: FontWeight.w500,
                        letterSpacing: spacing,
                        height: 1.2,
                        color: const Color(0xEBFFFFFF),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

/// Behind the symbol: a soft vignette, the opening line, the flash, the glow and the ring.
class _StagePainter extends CustomPainter {
  _StagePainter(this.t, this.c, this.icon);
  final double t;
  final Offset c; // centre of the symbol
  final double icon;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final mid = Offset(w / 2, h * 0.5);

    if (!kTizen) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = const RadialGradient(colors: [Color(0xFF15161A), Color(0xFF07080A)])
              .createShader(Rect.fromCircle(center: Offset(w / 2, h * 0.46), radius: h * 0.95)),
      );
    }

    // The opening line.
    final p = _inOutCubic(_seg(t, 0.15, 0.95));
    final la = _seg(t, 0.1, 0.4) * (1 - _seg(t, 0.95, 1.04));
    if (la > 0 && p > 0) {
      final lw = w * 0.62 * p;
      final rect = Rect.fromCenter(center: mid, width: lw, height: 2);
      Paint stripe(Color color) => Paint()
        ..shader = LinearGradient(colors: [
          color.withValues(alpha: 0),
          color,
          color.withValues(alpha: 0),
        ]).createShader(rect);
      if (!kTizen) {
        canvas.drawRect(Rect.fromCenter(center: mid, width: lw, height: 14), stripe(_red.withValues(alpha: 0.10 * la)));
        canvas.drawRect(Rect.fromCenter(center: mid, width: lw, height: 6), stripe(_red.withValues(alpha: 0.18 * la)));
      }
      canvas.drawRect(rect, stripe(Colors.white.withValues(alpha: 0.95 * la)));
    }

    // The flash when the line closes and the glow that spreads from the symbol.
    if (!kTizen) {
      final fl = _seg(t, 0.95, 1.2);
      if (fl > 0 && fl < 1) {
        canvas.drawCircle(
          mid,
          h * 0.35,
          Paint()
            ..shader = RadialGradient(colors: [
              const Color(0xFFFFE9E4).withValues(alpha: 0.30 * (1 - fl)),
              const Color(0x00FFFFFF),
            ]).createShader(Rect.fromCircle(center: mid, radius: h * 0.35)),
        );
      }
      final b = _seg(t, 0.95, 2.3);
      if (b > 0 && b < 1) {
        final r = h * (0.18 + 0.42 * _outCubic(b));
        final a = 0.30 * math.pow(1 - b, 1.5).toDouble();
        canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = RadialGradient(colors: [
              _red.withValues(alpha: a),
              _red.withValues(alpha: a * 0.35),
              _red.withValues(alpha: 0),
            ], stops: const [0, 0.6, 1])
                .createShader(Rect.fromCircle(center: c, radius: r)),
        );
      }
    }

    // One thin ring.
    final rg = _seg(t, 0.98, 1.95);
    if (rg > 0 && rg < 1) {
      canvas.drawCircle(
        c,
        icon * (0.5 + 0.95 * _outCubic(rg)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Colors.white.withValues(alpha: 0.35 * math.pow(1 - rg, 1.2).toDouble()),
      );
    }
  }

  @override
  bool shouldRepaint(_StagePainter old) => old.t != t || old.c != c || old.icon != icon;
}

/// A soft bright band moving across the symbol.
class _ShinePainter extends CustomPainter {
  _ShinePainter(this.p);
  final double p;

  @override
  void paint(Canvas canvas, Size size) {
    if (p <= 0 || p >= 1) return;
    final band = size.width * 0.3;
    final x = -size.width * 0.4 + _outCubic(p) * size.width * 1.8;
    final r = Rect.fromLTWH(x, -size.height * 0.1, band, size.height * 1.2);
    canvas.save();
    canvas.skew(-0.35, 0);
    canvas.drawRect(
      r,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = LinearGradient(colors: [
          const Color(0x00FFFFFF),
          Colors.white.withValues(alpha: 0.5 * math.sin(p * math.pi)),
          const Color(0x00FFFFFF),
        ]).createShader(r),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ShinePainter old) => old.p != p;
}

/// Shown only if the brand symbol picture is missing.
class _FallbackMark extends StatelessWidget {
  const _FallbackMark();

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: const Color(0xFF18181C), borderRadius: BorderRadius.circular(40)),
        child: const Icon(Icons.play_arrow_rounded, color: _red, size: 120),
      );
}
