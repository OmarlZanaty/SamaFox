import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ambient_clock.dart';

/// #43 — "لو اسم الروم طويل ومش ظاهر كامل، يمشي من الشمال لليمين لحد ما يظهر
/// الاسم كامل — سواء داخل الروم أو على كارت الروم في القائمة بالخارج."
///
/// Renders exactly like a normal single-line [Text] when the string fits, and
/// only starts scrolling when it genuinely overflows — a name that fits should
/// never wander, which is why this measures first instead of animating
/// unconditionally.
///
/// It scrolls for as long as it is on screen. The text is drawn once and then
/// only moved, at [AmbientClock]'s low rate.
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
    this.velocity = 26,
    this.pause = const Duration(seconds: 1),
    this.gap = 40,
  });

  final String text;
  final TextStyle? style;

  /// Alignment used only in the non-overflowing case.
  final TextAlign textAlign;

  /// Logical pixels per second.
  final double velocity;

  /// Hold at each end before travelling back.
  final Duration pause;

  /// Blank space after the text before it wraps back into view.
  final double gap;

  /// How far the text has travelled after [elapsed]: hold, go to [max], hold,
  /// come back, and again for ever.
  @visibleForTesting
  static double offsetAt(Duration elapsed, double max, double velocity, Duration pause) {
    if (max <= 0) return 0;
    final travel = (max / velocity * 1000).clamp(600, 20000).toDouble();
    final hold = pause.inMilliseconds.toDouble();
    final t = elapsed.inMilliseconds % (2 * (travel + hold));
    if (t < hold) return 0;
    if (t < hold + travel) return max * (t - hold) / travel;
    if (t < 2 * hold + travel) return max;
    return max * (1 - (t - 2 * hold - travel) / travel);
  }

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> {
  final AmbientClock _clock = AmbientClock();
  final ValueNotifier<double> _offset = ValueNotifier(0);
  double _max = 0;

  @override
  void initState() {
    super.initState();
    _clock.addListener(_move);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock.onScreen = TickerMode.of(context);
  }

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A renamed room restarts the cycle from the beginning.
    if (oldWidget.text != widget.text) {
      _clock.reset();
      _offset.value = 0;
    }
  }

  // The notifier only tells its listeners when the value changes, so the
  // pauses at each end cost no frames.
  void _move() => _offset.value =
      MarqueeText.offsetAt(_clock.elapsed, _max, widget.velocity, widget.pause);

  @override
  void dispose() {
    _clock.dispose();
    _offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();

        final overflows = painter.width > constraints.maxWidth;
        _max = overflows ? painter.width + widget.gap - constraints.maxWidth : 0;
        _clock.wanted = overflows;
        final height = painter.height;
        painter.dispose();
        if (!overflows) {
          return Text(
            widget.text,
            maxLines: 1,
            textAlign: widget.textAlign,
            style: style,
          );
        }

        // The start of the name is on the right in an Arabic layout, so the
        // text travels right there and left in a left-to-right one.
        final sign = Directionality.of(context) == TextDirection.rtl ? 1.0 : -1.0;
        return RepaintBoundary(
          child: SizedBox(
            width: math.max(0, constraints.maxWidth),
            height: height,
            child: ClipRect(
              child: ValueListenableBuilder<double>(
                valueListenable: _offset,
                builder: (_, offset, child) => Transform.translate(
                  offset: Offset(sign * offset, 0),
                  child: child,
                ),
                child: OverflowBox(
                  alignment: AlignmentDirectional.centerStart,
                  maxWidth: double.infinity,
                  child: RepaintBoundary(
                    child: Text(widget.text, maxLines: 1, softWrap: false, style: style),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
