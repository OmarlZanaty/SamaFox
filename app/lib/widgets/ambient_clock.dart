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
class AmbientClock extends ChangeNotifier with WidgetsBindingObserver {
  AmbientClock({this.step = const Duration(milliseconds: 33)}) {
    WidgetsBinding.instance.addObserver(this);
  }

  final Duration step;

  /// Time the clock has actually run; it stands still while paused.
  Duration elapsed = Duration.zero;

  Timer? _timer;
  bool _wanted = false;
  bool _onScreen = true;
  bool _foreground = true;

  bool get running => _timer != null;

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
    if (run && _timer == null) {
      _timer = Timer.periodic(step, (_) {
        elapsed += step;
        notifyListeners();
      });
    } else if (!run) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
