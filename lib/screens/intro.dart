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

/// The start animation, made in code (no video): a light arc sweeps over the dark screen leaving
/// pixie dust, the logo is drawn in code (outline traced by a glowing point, then triangle and dot
/// with a burst of sparkles), a light runs over it and the app name is revealed. The startup sound (assets/intro_sound.mp3) is built
/// to the same timing. Shown once per app start, then [next]. Any key or tap skips it.
class IntroGate extends StatefulWidget {
  const IntroGate({super.key, required this.next});
  final Widget next;

  static bool _shown = false;

  @override
  State<IntroGate> createState() => _IntroGateState();
}

class _IntroGateState extends State<IntroGate> with SingleTickerProviderStateMixin {
  static const _length = Duration(milliseconds: 4400);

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
double _inOutSine(double x) => -(math.cos(math.pi * x) - 1) / 2;
double _backOut(double x) {
  const c1 = 1.70158, c3 = c1 + 1;
  return 1 + c3 * math.pow(x - 1, 3).toDouble() + c1 * math.pow(x - 1, 2).toDouble();
}

const _red = Color(0xFFE3262F);
const _introLength = 4.4;
const _impact = 2.35;

/// The intro, in the order the startup sound plays it (see assets/intro_sound.mp3):
///   0.10 - 1.45  a light arc sweeps over the dark screen leaving pixie dust (whoosh + glass pings)
///   1.00 - 2.15  the logo is drawn in code: its outline is traced by a glowing point
///   1.95 - 2.45  the play triangle grows in
///   2.35         the white dot pops: flash, bloom, ring of sparkles (the impact of the sound)
///   2.55 - 3.25  a light runs across the logo
///   2.70 - 3.55  the name is revealed by a travelling light
///   3.90 - 4.40  the picture fades out into the app
/// A website brand symbol (Settings -> App look) replaces the drawn logo with that picture.
class _LiteIntro extends StatelessWidget {
  const _LiteIntro({required this.t});
  final double t;

  @override
  Widget build(BuildContext context) {
    final name = (RemoteBrand.introName.isNotEmpty ? RemoteBrand.introName : kAppName).toUpperCase();
    final custom = RemoteBrand.symbol;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      final icon = math.min(h * 0.34, w * 0.5);
      final c = Offset(w / 2, h * 0.5 - h * 0.035);
      Widget? picture;
      if (custom != null) {
        final land = _seg(t, _impact - 0.05, _impact + 0.45);
        picture = Positioned(
          left: c.dx - icon / 2,
          top: c.dy - icon / 2,
          width: icon,
          height: icon,
          child: Opacity(
            opacity: land,
            child: Transform.scale(
              scale: 0.9 + 0.1 * _outCubic(land),
              child: Image(image: custom, fit: BoxFit.contain, errorBuilder: (_, __, ___) => const _FallbackMark()),
            ),
          ),
        );
      }
      return ColoredBox(
        color: const Color(0xFF05060D),
        child: CustomPaint(
          size: Size(w, h),
          painter: _IntroPainter(t: t, c: c, icon: icon, drawLogo: custom == null, name: name),
          child: picture == null ? null : Stack(fit: StackFit.expand, children: [picture]),
        ),
      );
    });
  }
}

class _Dust {
  const _Dust(this.t0, this.dx, this.dy, this.life, this.size, this.drift, this.phase);
  final double t0, dx, dy, life, size, drift, phase;
}

final List<_Dust> _dust = () {
  final r = math.Random(5);
  return List.generate(kTizen ? 18 : 46, (k) {
    final n = kTizen ? 18 : 46;
    final te = 0.10 + 1.35 * math.pow(k / n, 0.9).toDouble();
    double u(double a, double b) => a + r.nextDouble() * (b - a);
    return _Dust(te, u(-.03, .03), u(-.03, .03), u(.7, 1.2), u(1.6, 3.8), u(-.02, .02), r.nextDouble() * 6.3);
  });
}();

final List<Offset> _bgStars = () {
  final r = math.Random(9);
  return List.generate(kTizen ? 0 : 40, (_) => Offset(r.nextDouble(), r.nextDouble()));
}();

/// The whole picture on one canvas: backdrop, light arc, pixie dust, the logo drawn in code,
/// bloom, burst, shine, and the name.
class _IntroPainter extends CustomPainter {
  _IntroPainter({required this.t, required this.c, required this.icon, required this.drawLogo, required this.name});
  final double t;
  final Offset c;
  final double icon;
  final bool drawLogo;
  final String name;

  Offset _bez(Size s, double u) {
    final p0 = Offset(-0.06 * s.width, 0.80 * s.height), p1 = Offset(0.22 * s.width, 0.10 * s.height);
    final p2 = Offset(0.62 * s.width, 0.04 * s.height), p3 = Offset(1.06 * s.width, 0.58 * s.height);
    final a = math.pow(1 - u, 3).toDouble(), b = 3 * u * math.pow(1 - u, 2).toDouble();
    final cc = 3 * u * u * (1 - u), d = u * u * u;
    return Offset(a * p0.dx + b * p1.dx + cc * p2.dx + d * p3.dx, a * p0.dy + b * p1.dy + cc * p2.dy + d * p3.dy);
  }

  void _star(Canvas canvas, Offset p, double r, double a, [Color col = Colors.white]) {
    if (a <= 0.01 || r <= 0.3) return;
    a = _clamp(a);
    if (!kTizen) {
      canvas.drawCircle(
        p,
        r * 2.2,
        Paint()
          ..shader = RadialGradient(colors: [col.withValues(alpha: a * 0.5), col.withValues(alpha: 0)])
              .createShader(Rect.fromCircle(center: p, radius: r * 2.2)),
      );
    }
    final l = r * 2.4, wd = r * 0.18;
    final path = Path()
      ..moveTo(p.dx - l, p.dy)
      ..lineTo(p.dx, p.dy - wd)
      ..lineTo(p.dx + l, p.dy)
      ..lineTo(p.dx, p.dy + wd)
      ..close()
      ..moveTo(p.dx, p.dy - l)
      ..lineTo(p.dx + wd, p.dy)
      ..lineTo(p.dx, p.dy + l)
      ..lineTo(p.dx - wd, p.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = col.withValues(alpha: a));
  }

  void _glowDot(Canvas canvas, Offset p, double r, double a) {
    canvas.drawCircle(
      p,
      r,
      Paint()
        ..shader = RadialGradient(colors: [
          Colors.white.withValues(alpha: 0.95 * a),
          const Color(0xFFFFCCC4).withValues(alpha: 0.5 * a),
          _red.withValues(alpha: 0),
        ], stops: const [0, 0.25, 1])
            .createShader(Rect.fromCircle(center: p, radius: r)),
    );
    _star(canvas, p, r * 0.26, a);
  }

  // The logo outline: centre line of the rounded square, from top-centre, clockwise (1024 space).
  static const _x0 = 80.0, _x1 = 944.0, _rad = 250.0;
  static final Path _outline = () {
    final p = Path()
      ..moveTo((_x0 + _x1) / 2, _x0)
      ..lineTo(_x1 - _rad, _x0)
      ..arcToPoint(const Offset(_x1, _x0 + _rad), radius: const Radius.circular(_rad))
      ..lineTo(_x1, _x1 - _rad)
      ..arcToPoint(const Offset(_x1 - _rad, _x1), radius: const Radius.circular(_rad))
      ..lineTo(_x0 + _rad, _x1)
      ..arcToPoint(const Offset(_x0, _x1 - _rad), radius: const Radius.circular(_rad))
      ..lineTo(_x0, _x0 + _rad)
      ..arcToPoint(const Offset(_x0 + _rad, _x0), radius: const Radius.circular(_rad))
      ..close();
    return p;
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (!kTizen) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = const RadialGradient(colors: [Color(0xFF131728), Color(0xFF05060D)])
              .createShader(Rect.fromCircle(center: Offset(w / 2, h * 0.46), radius: h)),
      );
      final fadeIn = _seg(t, 0, 0.5);
      for (var i = 0; i < _bgStars.length; i++) {
        final a = (0.16 + 0.14 * math.sin(t * (1 + (i % 6) * 0.4) * 2 + i)) * fadeIn;
        canvas.drawCircle(Offset(_bgStars[i].dx * w, _bgStars[i].dy * h), 1.1,
            Paint()..color = const Color(0xFFCCD8FF).withValues(alpha: a));
      }
    }

    // ---- light arc: a comet with a glowing head
    final u = _inOutSine(_seg(t, 0.10, 1.45));
    final shrink = _seg(t, 1.45, 1.85);
    final s0 = math.max(0.0, u - 0.34) + shrink * 0.34, s1 = u;
    if (t > 0.1 && s1 > s0 + 0.002) {
      const n = 48;
      for (var i = 0; i < n; i++) {
        final f = (i + 1) / n;
        final a = _bez(size, s0 + (s1 - s0) * i / n), b = _bez(size, s0 + (s1 - s0) * (i + 1) / n);
        final p = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
        if (!kTizen) {
          canvas.drawLine(a, b, p..strokeWidth = 16 * (0.4 + 0.6 * f)..color = _red.withValues(alpha: 0.07 * f));
          canvas.drawLine(a, b, p..strokeWidth = 7 * (0.4 + 0.6 * f)..color = _red.withValues(alpha: 0.16 * f));
        }
        canvas.drawLine(a, b,
            p..strokeWidth = (2.6 + 3 * f) * (0.4 + 0.6 * f)..color = const Color(0xFFFFF5EB).withValues(alpha: 0.95 * f));
      }
      _glowDot(canvas, _bez(size, s1), 34, 1 - shrink);
    }
    // ---- pixie dust dropping off the arc
    for (final d in _dust) {
      final age = t - d.t0;
      if (age <= 0 || age >= d.life) continue;
      final o = _bez(size, _inOutSine(_seg(d.t0, 0.10, 1.45)));
      final p = Offset(o.dx + d.dx * w + d.drift * w * age * 3, o.dy + d.dy * h + h * 0.11 * math.pow(age, 1.3).toDouble());
      final a = math.sin(math.pi * age / d.life) * (0.6 + 0.4 * math.sin(30 * t + d.phase));
      _star(canvas, p, d.size, a * 0.9, const Color(0xFFFFEDE0));
    }

    // ---- bloom + flash at the impact
    final b = _seg(t, _impact, 3.7);
    if (b > 0 && !kTizen) {
      final a = 0.28 * math.pow(math.sin(math.pi * math.min(1.0, b * 1.15)), 1.2).toDouble() + 0.10 * _seg(t, 2.9, 3.6);
      final r = h * (0.25 + 0.2 * _outCubic(b));
      canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = RadialGradient(colors: [_red.withValues(alpha: a), _red.withValues(alpha: a * 0.3), _red.withValues(alpha: 0)],
                    stops: const [0, 0.6, 1])
                .createShader(Rect.fromCircle(center: c, radius: r)));
      final fl = _seg(t, _impact, _impact + 0.27);
      if (fl > 0 && fl < 1) {
        canvas.drawCircle(
            c,
            h * 0.4,
            Paint()
              ..shader = RadialGradient(colors: [const Color(0xFFFFEDE6).withValues(alpha: 0.4 * (1 - fl)), const Color(0x00FFFFFF)])
                  .createShader(Rect.fromCircle(center: c, radius: h * 0.4)));
      }
    }

    // ---- the logo, drawn in code
    if (drawLogo) _logo(canvas);

    // ---- burst of sparkles and one ring
    final bs = _seg(t, _impact, 3.15);
    if (bs > 0 && bs < 1) {
      canvas.drawCircle(
          c,
          icon * (0.15 + 0.95 * _outCubic(bs)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6
            ..color = Colors.white.withValues(alpha: 0.5 * (1 - bs)));
      final cnt = kTizen ? 6 : 12;
      for (var k = 0; k < cnt; k++) {
        final an = k * 2 * math.pi / cnt + (k % 3) * 0.05;
        final r = icon * (0.22 + 0.7 * _outCubic(bs)) * (0.85 + 0.3 * ((k * 7) % 5) / 4);
        _star(canvas, c + Offset(math.cos(an), math.sin(an)) * r, 7 * (1 - bs * 0.6),
            math.pow(1 - bs, 0.8).toDouble() * (0.6 + 0.4 * math.sin(25 * t + k)), const Color(0xFFFFE6DC));
      }
    }

    _wordmark(canvas, size);

    _footer(canvas, size);
    final out = _seg(t, 3.9, _introLength);
    if (out > 0) canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF05060D).withValues(alpha: out));
  }

  void _logo(Canvas canvas) {
    final sc = icon / 1024;
    canvas.save();
    canvas.translate(c.dx - icon / 2, c.dy - icon / 2);
    canvas.scale(sc);
    final fa = _seg(t, 1.4, 2.3);
    if (fa > 0) {
      canvas.drawRRect(RRect.fromLTRBR(98, 98, 926, 926, const Radius.circular(232)),
          Paint()..color = const Color(0xFF1B1B1F).withValues(alpha: fa));
    }
    final ta = _outCubic(_seg(t, 1.95, 2.45));
    if (ta > 0) {
      final k = 0.55 + 0.45 * ta;
      canvas.save();
      canvas.translate(500, 512);
      canvas.scale(k);
      canvas.translate(-500, -512);
      canvas.drawPath(
          Path()
            ..moveTo(356, 266)
            ..lineTo(356, 758)
            ..lineTo(787, 512)
            ..close(),
          Paint()..color = _red.withValues(alpha: ta));
      canvas.restore();
    }
    final dt = _seg(t, _impact, _impact + 0.45);
    if (dt > 0) canvas.drawCircle(const Offset(501, 512), 42 * math.max(0.0, _backOut(dt)), Paint()..color = Colors.white);

    final p = _inOutSine(_seg(t, 1.0, 2.15));
    if (p > 0) {
      final metric = _outline.computeMetrics().first;
      final len = metric.length * p;
      canvas.drawPath(
          metric.extractPath(0, len),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 36
            ..strokeJoin = StrokeJoin.round
            ..color = _red);
      if (p < 1) {
        final tan = metric.getTangentForOffset(len);
        if (tan != null) {
          final pt = c - Offset(icon / 2, icon / 2) + tan.position * sc;
          canvas.restore();
          _glowDot(canvas, pt, 40, 1);
          return;
        }
      }
    }
    canvas.restore();
    // light running across the logo
    final sh = _seg(t, 2.55, 3.25);
    if (sh > 0 && sh < 1) {
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: icon * 0.9, height: icon * 0.9), Radius.circular(icon * 0.24)));
      final x = c.dx - icon * 0.9 + _outCubic(sh) * icon * 2.0;
      final r = Rect.fromLTWH(x, c.dy - icon, icon * 0.32, icon * 2);
      canvas.translate(0, 0);
      canvas.drawRect(
          r,
          Paint()
            ..blendMode = BlendMode.plus
            ..shader = LinearGradient(colors: [
              const Color(0x00FFFFFF),
              Colors.white.withValues(alpha: 0.5 * math.sin(sh * math.pi)),
              const Color(0x00FFFFFF),
            ]).createShader(r));
      canvas.restore();
    }
  }

  void _wordmark(Canvas canvas, Size size) {
    final wp = _inOutSine(_seg(t, 2.7, 3.55));
    if (wp <= 0) return;
    final fs = size.height * 0.058;
    final tp = TextPainter(
      text: TextSpan(
        text: name,
        style: TextStyle(fontSize: fs, fontWeight: FontWeight.w500, letterSpacing: fs * 0.22, color: const Color(0xEDFFFFFF)),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final tw = tp.width, x0 = c.dx - tw / 2, y0 = c.dy + icon / 2 + size.height * 0.11 - fs;
    final edge = x0 - 40 + (tw + 80) * wp;
    final area = Rect.fromLTWH(x0 - 10, y0 - 6, tw + 20, fs * 1.8);
    canvas.saveLayer(area, Paint());
    tp.paint(canvas, Offset(x0, y0));
    // reveal everything left of the travelling edge, soft at the edge
    final m = Rect.fromLTRB(edge - 70, area.top, edge, area.bottom);
    canvas.drawRect(
        Rect.fromLTRB(area.left, area.top, edge - 70, area.bottom), Paint()..blendMode = BlendMode.dstIn..color = Colors.white);
    canvas.drawRect(
        m,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = const LinearGradient(colors: [Colors.white, Color(0x00FFFFFF)]).createShader(m));
    canvas.drawRect(Rect.fromLTRB(edge, area.top, area.right + 100, area.bottom), Paint()..blendMode = BlendMode.dstIn..color = const Color(0x00000000));
    canvas.restore();
    if (wp < 1) {
      final g = Rect.fromLTRB(edge - 30, y0 - 4, edge + 30, y0 + fs * 1.4);
      canvas.drawRect(
          g,
          Paint()
            ..shader = LinearGradient(colors: [
              const Color(0x00FFFFFF),
              const Color(0xFFFFE6E0).withValues(alpha: 0.55 * math.sin(wp * math.pi)),
              const Color(0x00FFFFFF),
            ]).createShader(g));
      _star(canvas, Offset(edge, y0 + fs * 0.55), 8, math.sin(wp * math.pi));
    }
  }

  /// A hairline progress bar and a quiet credit line, like a product from an established company.
  void _footer(Canvas canvas, Size size) {
    final a = _seg(t, 2.9, 3.4) * (1 - _seg(t, 3.9, 4.2));
    if (a <= 0) return;
    final y = size.height * 0.915, bw = math.min(size.width * 0.22, 220.0);
    final x0 = size.width / 2 - bw / 2;
    canvas.drawRect(Rect.fromLTWH(x0, y, bw, 1.5), Paint()..color = Colors.white.withValues(alpha: 0.10 * a));
    canvas.drawRect(Rect.fromLTWH(x0, y, bw * _inOutSine(_seg(t, 2.9, 3.9)), 1.5), Paint()..color = _red.withValues(alpha: 0.9 * a));
    final fs = size.height * 0.022;
    final tp = TextPainter(
      text: TextSpan(
        text: 'BWP EXPERTS LIMITED',
        style: TextStyle(fontSize: fs, letterSpacing: fs * 0.3, color: Colors.white.withValues(alpha: 0.38 * a)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width / 2 - tp.width / 2, y + 16));
  }

  @override
  bool shouldRepaint(_IntroPainter old) => old.t != t || old.c != c || old.icon != icon || old.name != name;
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
