import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../services/socket_service.dart';
import '../ambient_clock.dart';

/// A CP pair sitting on two neighbouring seats.
class CpEffectPair {
  const CpEffectPair({required this.link, required this.seatA, required this.seatB});
  final CpSeatLink link;
  final int seatA;
  final int seatB;
}

/// تأثير CP Level — a premium heart drawn around two CP partners who sit on
/// neighbouring mics.
///
/// Layered BEHIND the seat grid (see SeatsGrid), so faces, mics, names and the
/// coins line always stay on top of it. It is removed simply by not being in
/// the next seat snapshot: a partner leaving the mic or the room, or the level
/// no longer qualifying, all produce a snapshot without the link.
///
/// Everything it needs to know — which effect, how fast, for how long — comes
/// from the server (لوحة التحكم ← CP Level Management).
class CpSeatEffectLayer extends StatefulWidget {
  const CpSeatEffectLayer({
    super.key,
    required this.pairs,
    required this.seatKeys,
    required this.seatSize,
    this.badgesOnly = false,
  });

  final List<CpEffectPair> pairs;
  final Map<int, GlobalKey> seatKeys;
  final double seatSize;

  /// The grid mounts this twice: the heart BEHIND the seats, and with
  /// [badgesOnly] the CP-level badge IN FRONT of them, both from the same
  /// measured seat positions (so RTL rows never swap the badges — client
  /// 10/11 16:39 «الليفل الأصلي معكوس»).
  final bool badgesOnly;

  @override
  State<CpSeatEffectLayer> createState() => _CpSeatEffectLayerState();
}

class _CpSeatEffectLayerState extends State<CpSeatEffectLayer> {
  /// Only the heart layer animates (the badge layer never builds a clock).
  /// It beats for as long as the pair sits there.
  AmbientClock? _clock;

  /// The blurred parts of the heart, rendered once and then only moved.
  final CpHeartSprites _sprites = CpHeartSprites();

  /// Seat centres in this layer's coordinates, measured after layout.
  final Map<int, Offset> _centres = {};

  /// When each pair first appeared, for effects with a finite duration.
  final Map<String, DateTime> _since = {};

  @override
  void initState() {
    super.initState();
    if (!widget.badgesOnly) _clock = AmbientClock();
    _scheduleMeasure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock?.onScreen = TickerMode.of(context);
  }

  @override
  void didUpdateWidget(covariant CpSeatEffectLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final live = widget.pairs.map((p) => p.link.id).toSet();
    _since.removeWhere((k, _) => !live.contains(k));
    _scheduleMeasure();
  }

  void _scheduleMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  void _measure() {
    if (!mounted) return;
    final me = context.findRenderObject();
    if (me is! RenderBox || !me.hasSize) return;
    final next = <int, Offset>{};
    for (final p in widget.pairs) {
      for (final seat in [p.seatA, p.seatB]) {
        final box = widget.seatKeys[seat]?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize || !box.attached) continue;
        final topLeft = box.localToGlobal(Offset.zero, ancestor: me);
        // The avatar sits at the top of the card; its label is underneath.
        next[seat] = topLeft + Offset(box.size.width / 2, widget.seatSize / 2);
      }
    }
    bool changed = next.length != _centres.length;
    if (!changed) {
      for (final e in next.entries) {
        if ((_centres[e.key] ?? Offset.infinite) != e.value) {
          changed = true;
          break;
        }
      }
    }
    if (changed) setState(() => _centres..clear()..addAll(next));
  }

  @override
  void dispose() {
    _clock?.dispose();
    _sprites.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final visible = <_HeartSpec>[];
    for (final p in widget.pairs) {
      final a = _centres[p.seatA];
      final b = _centres[p.seatB];
      if (a == null || b == null) continue;
      final since = _since.putIfAbsent(p.link.id, () => now);
      final dur = p.link.durationSec;
      if (dur > 0 && now.difference(since).inSeconds >= dur) continue;
      visible.add(_HeartSpec(a: a, b: b, speed: p.link.animationSpeed.clamp(0.25, 4.0), level: p.link.level));
    }
    _clock?.wanted = visible.isNotEmpty;
    if (visible.isEmpty) {
      // Re-check once the seats have laid out.
      if (widget.pairs.isNotEmpty) _scheduleMeasure();
      return const SizedBox.expand();
    }
    if (widget.badgesOnly) {
      return RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _LevelBadgePainter(specs: visible, seatSize: widget.seatSize),
        ),
      );
    }
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: _HeartPainter(
          specs: visible,
          clock: _clock!,
          sprites: _sprites,
          seatSize: widget.seatSize,
          pixelRatio: math.min(2.0, MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0),
        ),
      ),
    );
  }
}

class _HeartSpec {
  const _HeartSpec({required this.a, required this.b, required this.speed, required this.level});
  final Offset a;
  final Offset b;
  final double speed;
  final int level;

  bool same(_HeartSpec o) => a == o.a && b == o.b && speed == o.speed && level == o.level;
}

const _turnDuration = Duration(milliseconds: 2600);

/// Bitmaps of everything blurred in the heart. A blur filter costs a render
/// pass every time it is drawn; a bitmap costs a copy.
class CpHeartSprites {
  final Map<String, ui.Image> _images = {};

  /// How many bitmaps have been rendered (for tests: it must not grow per frame).
  int rendered = 0;

  ui.Image _get(String key, Size size, double scale, void Function(Canvas) draw) {
    return _images.putIfAbsent(key, () {
      rendered++;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(scale);
      draw(canvas);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(
          (size.width * scale).ceil(), (size.height * scale).ceil());
      picture.dispose();
      return image;
    });
  }

  /// Only the current seat sizes are worth keeping. Called before a frame
  /// takes any bitmap, never while one is being drawn.
  void trim() {
    if (_images.length > 11) dispose();
  }

  void dispose() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
  }
}

class _HeartPainter extends CustomPainter {
  _HeartPainter({
    required this.specs,
    required this.clock,
    required this.sprites,
    required this.seatSize,
    required this.pixelRatio,
  }) : super(repaint: clock);

  final List<_HeartSpec> specs;
  final AmbientClock clock;
  final CpHeartSprites sprites;
  final double seatSize;
  final double pixelRatio;

  static const _gold = Color(0xFFFFD36E);
  static const _pink = Color(0xFFFF4F9A);
  static const _violet = Color(0xFFB36BFF);

  /// The classic parametric heart, normalised to roughly [-1,1] × [-1,1].
  static Offset _heart(double u) {
    final s = math.sin(u);
    final x = 16 * s * s * s;
    final y = 13 * math.cos(u) - 5 * math.cos(2 * u) - 2 * math.cos(3 * u) - math.cos(4 * u);
    return Offset(x / 17, -y / 17);
  }

  static Path _heartPath(Offset c, double w, double h, double squashX) {
    final path = Path();
    const steps = 96;
    for (var i = 0; i <= steps; i++) {
      final p = _heart(i / steps * 2 * math.pi);
      final pt = Offset(c.dx + p.dx * w / 2 * squashX, c.dy + p.dy * h / 2);
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    sprites.trim();
    final turns = clock.elapsed.inMicroseconds / _turnDuration.inMicroseconds;
    for (final s in specs) {
      _paintOne(canvas, s, turns);
    }
  }

  /// Draws [image] (rendered at [pixelRatio]) as a [size] box centred on [c].
  void _blit(Canvas canvas, ui.Image image, Offset c, Size size, double alpha) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromCenter(center: c, width: size.width, height: size.height),
      Paint()
        ..filterQuality = FilterQuality.low
        ..color = Colors.white.withValues(alpha: alpha),
    );
  }

  void _paintOne(Canvas canvas, _HeartSpec s, double turns) {
    // Not `t * speed` of a wrapped t: that jumped at every wrap.
    final phase = (turns * s.speed) % 1.0;
    final tau = 2 * math.pi;
    final mid = Offset((s.a.dx + s.b.dx) / 2, (s.a.dy + s.b.dy) / 2);
    final span = (s.a - s.b).distance;
    // Client 7/11: «صغره خليه محكوم علي اد المايكين» — the heart spans the two
    // partner mics only (each avatar in one lobe) and ends inside their name
    // labels, never on the row below. It was span + 1.75 seats wide and
    // 0.9× that tall.
    final w = span * 2.0;
    final h = math.min(w * 0.85, seatSize * 1.35);
    // Lobes sit ~0.17h above the curve's centre: put them on the avatars.
    final centre = mid + Offset(0, h * 0.17);

    // 3D: a slow turn about the vertical axis (x squash) with a pulse.
    final turn = math.sin(phase * tau);
    final squash = 0.86 + 0.14 * math.cos(phase * tau);
    final pulse = 1 + 0.035 * math.sin(phase * tau * 2);
    final ww = w * pulse;
    final hh = h * pulse;

    final glowAlpha = (0.55 + 0.25 * math.sin(phase * tau * 2)).clamp(0.0, 1.0);

    // Back face: the far side of the turning heart, dimmer and offset, is what
    // sells the depth.
    final back = _heartPath(centre + Offset(turn * seatSize * 0.18, 2), ww * 0.97, hh * 0.97, squash);
    canvas.drawPath(
      back,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = _violet.withOpacity(0.28),
    );

    final front = _heartPath(centre - Offset(turn * seatSize * 0.1, 0), ww, hh, squash);
    final bounds = front.getBounds();
    final gradient = SweepGradient(
      center: Alignment.center,
      transform: GradientRotation(phase * tau),
      colors: const [_gold, _pink, _violet, _gold],
    ).createShader(bounds);

    // Glow and soft fill: one cached bitmap, squashed and pulsed with the
    // heart. The fill keeps the shape readable without hiding anything.
    const pad = 30.0;
    final glowSize = Size(w + pad * 2, h + pad * 2);
    final glow = sprites._get('glow ${w.round()} ${h.round()}', glowSize, pixelRatio, (c) {
      final path = _heartPath(glowSize.center(Offset.zero), w, h, 1);
      final box = path.getBounds();
      c.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 10
          ..shader = const SweepGradient(colors: [_gold, _pink, _violet, _gold]).createShader(box)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      );
      c.drawPath(
        path,
        Paint()
          ..shader = RadialGradient(
            colors: [_pink.withValues(alpha: 0.10), _pink.withValues(alpha: 0.0)],
          ).createShader(box),
      );
    });
    _blit(
      canvas,
      glow,
      centre - Offset(turn * seatSize * 0.1, 0),
      Size(glowSize.width * squash * pulse, glowSize.height * pulse),
      glowAlpha,
    );
    // Crisp rim.
    canvas.drawPath(
      front,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..shader = gradient,
    );

    // Light pulses: heart outlines expanding outwards and fading.
    for (var k = 0; k < 2; k++) {
      final p = ((phase * 2) + k * 0.5) % 1.0;
      final ring = _heartPath(centre, ww * (1 + p * 0.12), hh * (1 + p * 0.12), squash);
      canvas.drawPath(
        ring,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * (1 - p)
          ..color = _gold.withOpacity(0.45 * (1 - p)),
      );
    }

    // Particles orbiting the rim.
    const dotBox = Size(12, 12);
    ui.Image dot(String key, Color color) => sprites._get(key, dotBox, pixelRatio, (c) {
          c.drawCircle(
            dotBox.center(Offset.zero),
            3,
            Paint()
              ..color = color
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2),
          );
        });
    final goldDot = dot('dot gold', _gold);
    final whiteDot = dot('dot white', Colors.white);
    final metrics = front.computeMetrics().toList();
    if (metrics.isNotEmpty) {
      final m = metrics.first;
      const count = 22;
      for (var i = 0; i < count; i++) {
        final f = ((i / count) + phase * 0.6) % 1.0;
        final tan = m.getTangentForOffset(f * m.length);
        if (tan == null) continue;
        final twinkle = 0.5 + 0.5 * math.sin((phase * 6 + i * 0.7) * tau);
        final r = 1.2 + 1.8 * twinkle;
        final outward = Offset(-tan.vector.dy, tan.vector.dx) * (3 + 4 * twinkle);
        _blit(
          canvas,
          i.isEven ? goldDot : whiteDot,
          tan.position + outward,
          dotBox * (r / 3),
          0.35 + 0.55 * twinkle,
        );
      }
    }

    // Crystal accent at the tip (the top cusp carries the level badge).
    _crystal(canvas, Offset(centre.dx, bounds.bottom), 4.5 + 1.5 * math.sin(phase * tau * 2 + 1), phase);
  }

  void _crystal(Canvas canvas, Offset c, double r, double phase) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(math.pi / 4 + math.sin(phase * 2 * math.pi) * 0.25);
    final rect = Rect.fromCenter(center: Offset.zero, width: r * 2, height: r * 2);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(colors: [Color(0xFFFFF4C2), _gold, Color(0xFFFF9EC7)]).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withOpacity(0.9),
    );
    canvas.restore();
    const haloBox = Size(52, 52);
    final halo = sprites._get('halo', haloBox, pixelRatio, (canvas) {
      canvas.drawCircle(
        haloBox.center(Offset.zero),
        13,
        Paint()
          ..color = _gold
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    });
    _blit(canvas, halo, c, haloBox * (r * 2.2 / 13), 0.35);
  }

  @override
  bool shouldRepaint(covariant _HeartPainter old) =>
      old.specs.length != specs.length ||
      old.seatSize != seatSize ||
      old.pixelRatio != pixelRatio ||
      Iterable<int>.generate(specs.length).any((i) => !specs[i].same(old.specs[i]));
}

/// The pair's CP level: a small pink heart with the number, on the heart's
/// top cusp between the two avatars. Painted in front of the seats.
class _LevelBadgePainter extends CustomPainter {
  _LevelBadgePainter({required this.specs, required this.seatSize});
  final List<_HeartSpec> specs;
  final double seatSize;

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in specs) {
      final mid = Offset((s.a.dx + s.b.dx) / 2, (s.a.dy + s.b.dy) / 2);
      final d = (seatSize * 0.46).clamp(16.0, 26.0);
      final c = mid - Offset(0, seatSize * 0.28);
      final heart = _HeartPainter._heartPath(c, d, d, 1);
      canvas.drawPath(heart, Paint()
        ..color = const Color(0xAAFF4FA3)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
      canvas.drawPath(heart, Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: [Color(0xFFFF7AB8), Color(0xFFE0186C)],
        ).createShader(heart.getBounds()));
      canvas.drawPath(heart, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = const Color(0xFFFFD36E));
      final tp = TextPainter(
        text: TextSpan(text: '${s.level}', style: TextStyle(
          color: Colors.white, fontWeight: FontWeight.w900, fontSize: d * 0.42, height: 1)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2 + d * 0.06));
    }
  }

  @override
  bool shouldRepaint(covariant _LevelBadgePainter old) =>
      old.specs.length != specs.length ||
      old.seatSize != seatSize ||
      Iterable<int>.generate(specs.length).any((i) => !specs[i].same(old.specs[i]));
}
