import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/widgets/room/room_game_win_strip.dart';
import 'package:samafox/widgets/room/room_win_announcement.dart';

GameWinAnnouncement _win(int id) => GameWinAnnouncement.fromMap({
      'id': id,
      'userId': id,
      'name': 'player$id',
      'gameName': 'wheel',
      'winCoins': 100 + id,
    });

Finder _bar(int id) => find.byKey(ValueKey(_win(id).key));

void main() {
  late StreamController<GameWinAnnouncement> wins;

  setUp(() => wins = StreamController<GameWinAnnouncement>.broadcast(sync: true));
  tearDown(() => wins.close());

  Future<void> mount(WidgetTester tester,
      {TextDirection direction = TextDirection.rtl}) async {
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: RoomGameWinStrip(roomId: 1, wins: wins.stream),
          ),
        ),
      ),
    ));
  }

  // The first pump after starting an animation only sets its start time.
  Future<void> run(WidgetTester tester, Duration time) async {
    await tester.pump();
    await tester.pump(time);
  }

  double left(WidgetTester tester, int id) => tester.getTopLeft(_bar(id)).dx;

  const slide = RoomGameWinStrip.slide;
  const past = Duration(milliseconds: 20);

  for (final direction in TextDirection.values) {
    testWidgets('enters from the left, stops 2s, leaves to the right ($direction)',
        (tester) async {
      await mount(tester, direction: direction);
      expect(find.byType(Text), findsNothing);
      final idle = tester.getSize(find.byType(RoomGameWinStrip));
      expect(idle.height, RoomGameWinStrip.height);

      wins.add(_win(1));
      await tester.pump();
      final width = idle.width;
      expect(left(tester, 1), -width);

      await tester.pump(slide ~/ 2);
      expect(left(tester, 1), inExclusiveRange(-width, 0));

      await tester.pump(slide ~/ 2 + past);
      expect(left(tester, 1), 0);

      await tester.pump(const Duration(milliseconds: 1900));
      expect(left(tester, 1), 0, reason: 'still standing before 2s');

      await tester.pump(const Duration(milliseconds: 120));
      await run(tester, slide ~/ 2);
      expect(left(tester, 1), inExclusiveRange(0, width));

      await tester.pump(slide ~/ 2 + past);
      await tester.pump();
      expect(_bar(1), findsNothing);
      expect(find.byType(Text), findsNothing);
      expect(tester.getSize(find.byType(RoomGameWinStrip)), idle);

      // Never comes back on its own.
      await tester.pump(const Duration(seconds: 30));
      expect(find.byType(Text), findsNothing);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  /// Plays whatever is queued and returns the ids in the order they stood still.
  Future<List<int>> drain(WidgetTester tester, Iterable<int> ids) async {
    final shown = <int>[];
    for (var step = 0; step < 400; step++) {
      await tester.pump(const Duration(milliseconds: 100));
      for (final id in ids) {
        if (_bar(id).evaluate().isNotEmpty &&
            left(tester, id) == 0 &&
            !shown.contains(id)) {
          shown.add(id);
        }
      }
    }
    return shown;
  }

  testWidgets('successive wins wait their turn, one bar at a time',
      (tester) async {
    await mount(tester);
    wins
      ..add(_win(1))
      ..add(_win(2))
      ..add(_win(3))
      ..add(_win(2)); // room copy of a broadcast win
    await tester.pump();
    expect(_bar(1), findsOneWidget);
    expect(_bar(2), findsNothing);
    expect(await drain(tester, [1, 2, 3]), [1, 2, 3]);
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('a burst keeps only the newest queued wins', (tester) async {
    await mount(tester);
    final ids = [for (var i = 1; i <= 12; i++) i];
    for (final id in ids) {
      wins.add(_win(id));
    }
    await tester.pump();
    expect(await drain(tester, ids), [1, 8, 9, 10, 11, 12]);
  });

  testWidgets('removal in the middle of a pass leaves no timer behind',
      (tester) async {
    await mount(tester);
    wins.add(_win(1));
    await run(tester, slide + past);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
