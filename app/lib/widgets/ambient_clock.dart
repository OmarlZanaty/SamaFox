import 'dart:async';

import 'package:flutter/widgets.dart';

/// The clock of decorations that run for as long as the user sits in a room.
///
/// A repeating [AnimationController] asks for a frame at the display's own rate
/// (60 to 120 a second) and every one of them re-renders the whole screen: that
/// is what heated the phones. This asks for about thirty, and none at all while
/// the app is in the background or the widget is off screen.
///
/// A [Timer] and not a Ticker on purpose: a Ticker schedules a frame on every
/// vsync whether or not anything changed.
///
/// All clocks tick off ONE timer. With a timer each, started at unrelated
/// moments, every clock asked for its own frames, and a few of them together
/// (names, CP heart, speaking rings) ran the screen at the display's rate again.
class AmbientClock extends ChangeNotifier with WidgetsBindingObserver {
  AmbientClock({this.step = period}) {
    WidgetsBinding.instance.addObserver(this);
  }

  /// Rounded to whole beats of [period].
  final Duration step;

  static const Duration period = Duration(milliseconds: 33);

  static final Set<AmbientClock> _running = {};
  static Timer? _timer;
  static int _beats = 0;

  static void _beat(Timer _) {
    _beats++;
    for (final clock in _running.toList(growable: false)) {
      // A listener may have stopped a later clock during this same beat.
      if (_running.contains(clock)) clock._onBeat();
    }
  }

  void _onBeat() {
    final every =
        (step.inMicroseconds / period.inMicroseconds).round().clamp(1, 1000);
    if (_beats % every != 0) return;
    elapsed += period * every;
    notifyListeners();
  }

  /// Time the clock has actually run; it stands still while paused.
  Duration elapsed = Duration.zero;

  bool _wanted = false;
  bool _onScreen = true;
  bool _foreground = true;

  bool get running => _running.contains(this);

  /// There is something to animate.
  set wanted(bool value) {
    _wanted = value;
    _sync();
  }

  /// `TickerMode.of(context)`: false under a page that covers this one.
  set onScreen(bool value) {
    _onScreen = value;
    _sync();
  }

  void reset() => elapsed = Duration.zero;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    _sync();
  }

  void _sync() {
    final run = _wanted && _onScreen && _foreground;
    if (run) {
      _running.add(this);
      _timer ??= Timer.periodic(period, _beat);
    } else {
      _stop();
    }
  }

  void _stop() {
    _running.remove(this);
    if (_running.isNotEmpty) return;
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
