import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../l10n/tr.dart';
import '../app_network_image.dart';
import 'room_win_announcement.dart';

/// Client 21/11: the game-win bar is a visitor, not furniture. It comes in from
/// the left, stands still for two seconds, leaves to the right and then draws
/// nothing until the next win; wins that arrive meanwhile wait their turn.
/// It keeps its height while idle so the room never jumps around it.
class RoomGameWinStrip extends StatefulWidget {
  const RoomGameWinStrip({super.key, required this.roomId, this.wins});
  final int roomId;

  /// Defaults to the app-wide game win stream.
  final Stream<GameWinAnnouncement>? wins;

  static const double height = 40; // client 7/11: a richer, readable strip
  static const Duration slide = Duration(milliseconds: 500);
  static const Duration hold = Duration(seconds: 2);

  /// Wins waiting behind the visible one; the oldest is dropped beyond this.
  static const int maxQueued = 5;

  @override
  State<RoomGameWinStrip> createState() => _RoomGameWinStripState();
}

class _RoomGameWinStripState extends State<RoomGameWinStrip>
    with TickerProviderStateMixin {
  final _queue = <GameWinAnnouncement>[];
  final _seen = <String>{};
  GameWinAnnouncement? _current;
  Timer? _hold;
  StreamSubscription<GameWinAnnouncement>? _sub;

  /// One sweep per new win, idle otherwise: a repeating shine repainted the
  /// room at 60 fps for as long as the user sat in it.
  late final AnimationController _shine;

  /// Horizontal position in strip widths: -1 off the left edge, 0 in place,
  /// 1 off the right edge. Physical directions, also in Arabic.
  late final AnimationController _slide;

  @override
  void initState() {
    super.initState();
    _shine =
        AnimationController(vsync: this, duration: const Duration(seconds: 3));
    _slide = AnimationController(
        vsync: this,
        lowerBound: -1,
        upperBound: 1,
        value: -1,
        // The movement is the point: keep it on "remove animations" phones.
        animationBehavior: AnimationBehavior.preserve);
    // Client 10/11 16:07: every game win in the app, not just this room's
    // (server: game_win_broadcast). `_seen` drops the room copy of a win.
    _sub = (widget.wins ?? RoomGameWins.stream).listen(_push);
  }

  @override
  void didUpdateWidget(covariant RoomGameWinStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.roomId != widget.roomId) {
      _hold?.cancel();
      _slide.value = -1; // also stops a slide in flight
      _queue.clear();
      _seen.clear();
      _current = null;
    }
  }

  void _push(GameWinAnnouncement w) {
    if (!mounted || w.coins <= 0 || !_seen.add(w.key)) return;
    if (_seen.length > 100) _seen.remove(_seen.first);
    _queue.add(w);
    if (_queue.length > RoomGameWinStrip.maxQueued) _queue.removeAt(0);
    if (_current == null) _next();
  }

  /// Enter, hold, exit. A stopped or disposed controller never completes the
  /// ticker future, so an abandoned pass cannot resume.
  void _next() {
    if (!mounted || _queue.isEmpty) return;
    setState(() => _current = _queue.removeAt(0));
    _slide.value = -1;
    _shine.forward(from: 0);
    _slide
        .animateTo(0,
            duration: RoomGameWinStrip.slide, curve: Curves.easeOutCubic)
        .then((_) {
      if (mounted) _hold = Timer(RoomGameWinStrip.hold, _leave);
    });
  }

  void _leave() {
    if (!mounted) return;
    _slide
        .animateTo(1,
            duration: RoomGameWinStrip.slide, curve: Curves.easeInCubic)
        .then((_) {
      if (!mounted) return;
      setState(() => _current = null);
      _next();
    });
  }

  @override
  void dispose() {
    _hold?.cancel();
    _sub?.cancel();
    _slide.dispose();
    _shine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = _current;
    return SizedBox(
        height: RoomGameWinStrip.height,
        width: double.infinity,
        child: w == null
            ? null
            : AnimatedBuilder(
                animation: _slide,
                builder: (context, child) => FractionalTranslation(
                    translation: Offset(_slide.value, 0), child: child),
                child: RepaintBoundary(
                    child: GestureDetector(
                    key: ValueKey(w.key),
                    onTap: () => showGameWinnerCard(context, w),
                    child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: const Color(0xFFFFDB81), width: 1.6),
                            gradient: const LinearGradient(colors: [
                              Color(0xFF2A1A05),
                              Color(0xFF8A6420),
                              Color(0xFFD9A93E),
                              Color(0xFF8A6420),
                              Color(0xFF2A1A05)
                            ]),
                            boxShadow: const [
                              BoxShadow(color: Color(0x665B410B), blurRadius: 6)
                            ]),
                        child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: AnimatedBuilder(
                              animation: _shine,
                              builder: (context, child) => CustomPaint(
                                  foregroundPainter: _RoyalShine(_shine.value),
                                  child: child),
                              child: Container(
                                  margin: const EdgeInsets.all(2),
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 5),
                                  decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                          color: const Color(0xFF977237),
                                          width: .5)),
                                  child: Row(
                                      textDirection: TextDirection.rtl,
                                      children: [
                                        SizedBox(
                                            width: 32,
                                            child: Stack(
                                                clipBehavior: Clip.none,
                                                alignment:
                                                    Alignment.bottomCenter,
                                                children: [
                                                  ClipOval(
                                                      child: w.avatar
                                                                  ?.isNotEmpty ==
                                                              true
                                                          ? AppNetworkImage(
                                                              w.avatar!,
                                                              width: 24,
                                                              height: 24,
                                                              fit: BoxFit.cover)
                                                          : const Icon(
                                                              Icons.person,
                                                              color: Color(
                                                                  0xFFFFDB81),
                                                              size: 22)),
                                                  const Positioned(
                                                      top: -9,
                                                      child: Text('♛',
                                                          style: TextStyle(
                                                              color: Color(
                                                                  0xFFFFDE86),
                                                              fontSize: 16,
                                                              height: 1))),
                                                ])),
                                        const SizedBox(width: 3),
                                        Expanded(
                                            child: Text(
                                                tr('${w.name} ربح في ${w.game}',
                                                    '${w.name} won in ${w.game}'),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    color: Color(0xFFFFEBC4),
                                                    fontSize: 13,
                                                    fontWeight:
                                                        FontWeight.w800))),
                                        const SizedBox(width: 4),
                                        if (w.icon?.isNotEmpty == true)
                                          AppNetworkImage(w.icon!,
                                              width: 20, height: 20)
                                        else
                                          const Icon(Icons.casino,
                                              size: 20,
                                              color: Color(0xFFFFD67A)),
                                        const SizedBox(width: 5),
                                        Flexible(
                                            child: FittedBox(
                                                child: ShaderMask(
                                                    blendMode: BlendMode.srcIn,
                                                    shaderCallback: (r) =>
                                                        const LinearGradient(
                                                            colors: [
                                                              Color(0xFFFFF5CA),
                                                              Color(0xFFE9B344),
                                                              Color(0xFFFFE6A3)
                                                            ]).createShader(r),
                                                    child: Text(
                                                        '🪙 +${w.coins}',
                                                        textDirection:
                                                            TextDirection.ltr,
                                                        style: const TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 17,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w900))))),
                                      ])),
                            )))))));
  }
}

class _RoyalShine extends CustomPainter {
  _RoyalShine(this.progress);
  final double progress;
  @override
  void paint(Canvas canvas, Size size) {
    final x = (size.width + 70) * progress - 70;
    final rect = Rect.fromLTWH(x, 0, 50, size.height);
    canvas.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(colors: [
            Colors.transparent,
            Color(0x44FFF0B6),
            Colors.transparent
          ]).createShader(rect));
    for (var i = 0; i < 9; i++) {
      final opacity = (.15 + .25 * math.sin(progress * math.pi * 2 + i).abs());
      final p = Offset(size.width * ((i * .137 + .08) % 1),
          3 + (i % 3) * (size.height - 6) / 3);
      final paint = Paint()
        ..color = const Color(0xFFFFE1A0).withOpacity(opacity)
        ..strokeWidth = .7;
      canvas.drawLine(
          p - const Offset(1.5, 0), p + const Offset(1.5, 0), paint);
      canvas.drawLine(
          p - const Offset(0, 1.5), p + const Offset(0, 1.5), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RoyalShine oldDelegate) =>
      oldDelegate.progress != progress;
}
