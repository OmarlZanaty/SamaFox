// The CP heart and the room name must move for as long as they are on screen
// (a heat fix once stopped them after a few turns), at a low frame rate, and
// not at all in the background.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/services/socket_service.dart';
import 'package:samafox/widgets/ambient_clock.dart';
import 'package:samafox/widgets/marquee_text.dart';
import 'package:samafox/widgets/room/cp_seat_effect.dart';

const _link = CpSeatLink(
    userA: 1, userB: 2, level: 3, effectKey: 'heart3d', animationSpeed: 1, priority: 10);

Widget _marquee({bool ticking = true}) => MaterialApp(
      home: Scaffold(
        body: TickerMode(
          enabled: ticking,
          child: const SizedBox(
            width: 120,
            child: MarqueeText('a very long room name that cannot possibly fit here',
                style: TextStyle(fontSize: 16)),
          ),
        ),
      ),
    );

double _dx(WidgetTester tester) => tester
    .getTopLeft(find.descendant(of: find.byType(MarqueeText), matching: find.byType(Text)))
    .dx;

/// Distinct positions seen over [seconds].
Future<int> _positions(WidgetTester tester, int seconds) async {
  final seen = <int>{};
  for (var i = 0; i < seconds * 4; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    seen.add(_dx(tester).round());
  }
  return seen.length;
}

void main() {
  test('marquee ping-pong never ends', () {
    const pause = Duration(seconds: 1);
    double at(int ms) => MarqueeText.offsetAt(Duration(milliseconds: ms), 52, 26, pause);
    expect(at(500), 0);
    expect(at(2000), 26);
    expect(at(3500), 52);
    expect(at(5000), 26);
    // Cycle = 6 s: still the same a thousand cycles later.
    expect(at(6000 * 1000 + 2000), 26);
  });

  testWidgets('room name still scrolls long after two round trips', (tester) async {
    await tester.pumpWidget(_marquee());
    expect(await _positions(tester, 10), greaterThan(3));
    await tester.pump(const Duration(minutes: 10));
    expect(await _positions(tester, 30), greaterThan(3));
  });

  testWidgets('covered page and background app get no frames', (tester) async {
    await tester.pumpWidget(_marquee(ticking: false));
    expect(await _positions(tester, 6), 1);

    await tester.pumpWidget(_marquee());
    await tester.pump(const Duration(seconds: 3));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final clockless = _dx(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(_dx(tester), clockless);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await _positions(tester, 6), greaterThan(1));
  });

  testWidgets('clock runs only when wanted, on screen and in front', (tester) async {
    final clock = AmbientClock();
    var ticks = 0;
    clock.addListener(() => ticks++);
    expect(clock.running, isFalse);
    clock.wanted = true;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // About thirty a second, not the display rate.
    expect(ticks, inInclusiveRange(28, 31));
    clock.onScreen = false;
    expect(clock.running, isFalse);
    clock.onScreen = true;
    clock.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(clock.running, isFalse);
    clock.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(clock.running, isTrue);
    clock.dispose();
  });

  testWidgets('CP heart keeps beating and renders its blurs only once', (tester) async {
    final keys = {1: GlobalKey(), 2: GlobalKey()};
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 300,
          height: 200,
          child: Stack(children: [
            for (final seat in [1, 2])
              Positioned(
                left: seat == 1 ? 40 : 160,
                top: 60,
                child: SizedBox(key: keys[seat], width: 60, height: 80),
              ),
            Positioned.fill(
              child: CpSeatEffectLayer(
                pairs: const [CpEffectPair(link: _link, seatA: 1, seatB: 2)],
                seatKeys: keys,
                seatSize: 60,
              ),
            ),
          ]),
        ),
      ),
    ));
    await tester.pump();
    final paint = find.descendant(
        of: find.byType(CpSeatEffectLayer), matching: find.byType(CustomPaint));
    expect(paint, findsOneWidget);
    final painter = tester.widget<CustomPaint>(paint).painter!;
    var repaints = 0;
    void count() => repaints++;
    painter.addListener(count);
    // Far past the old three turns (7.8 s).
    await tester.pump(const Duration(seconds: 60));
    repaints = 0;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(repaints, greaterThan(20));
    final sprites = (painter as dynamic).sprites as CpHeartSprites;
    expect(sprites.rendered, lessThanOrEqualTo(4));
    painter.removeListener(count);
    expect(tester.takeException(), isNull);
  });
}
