import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/services/socket_service.dart';
import 'package:samafox/widgets/room/room_game_win_strip.dart';
import 'package:samafox/widgets/room/room_supporters_slot.dart';
import 'package:samafox/widgets/room/room_top_supporters.dart';
import 'package:samafox/widgets/room/room_win_announcement.dart';

void main() {
  final supporters = [
    RoomParticipant(userId: 1, name: 'gold'),
    RoomParticipant(userId: 2, name: 'silver'),
  ];

  Future<void> mount(
    WidgetTester tester, {
    required List<RoomParticipant> items,
    required Stream<GameWinAnnouncement> wins,
    ValueChanged<RoomParticipant>? onTap,
    TextDirection direction = TextDirection.rtl,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: RoomSupportersSlot(
              supporters: items,
              onTapSupporter: onTap ?? (_) {},
              winStrip: RoomGameWinStrip(roomId: 1, wins: wins),
            ),
          ),
        ),
      ),
    ));
  }

  testWidgets('full size, under the close button on the left in Arabic',
      (tester) async {
    RoomParticipant? tapped;
    await mount(tester,
        items: supporters,
        wins: const Stream.empty(),
        onTap: (u) => tapped = u);
    final row = find.byType(RoomTopSupporters);
    expect(tester.widget<RoomTopSupporters>(row).scale, 1.0);
    // Two 64x54 crests, not squeezed by any FittedBox.
    expect(tester.getRect(row), const Rect.fromLTWH(12, 0, 128, 54));
    await tester.tapAt(const Offset(44, 27));
    expect(tapped?.userId, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('follows the close button to the right in English',
      (tester) async {
    await mount(tester,
        items: supporters,
        wins: const Stream.empty(),
        direction: TextDirection.ltr);
    expect(tester.getRect(find.byType(RoomTopSupporters)).right, 348);
  });

  testWidgets('a passing win covers the supporters without moving anything',
      (tester) async {
    final wins = StreamController<GameWinAnnouncement>.broadcast(sync: true);
    addTearDown(wins.close);
    await mount(tester, items: supporters, wins: wins.stream);
    final slot = tester.getRect(find.byType(RoomSupportersSlot));
    final row = tester.getRect(find.byType(RoomTopSupporters));
    expect(slot.height, RoomSupportersSlot.height);

    wins.add(GameWinAnnouncement.fromMap(
        {'id': 1, 'name': 'a', 'gameName': 'wheel', 'winCoins': 5}));
    await tester.pump();
    await tester.pump(RoomGameWinStrip.slide);
    await tester.pump(const Duration(milliseconds: 20));

    final strip = tester.getRect(find.byType(RoomGameWinStrip));
    expect(strip.overlaps(row), isTrue);
    expect(tester.getRect(find.byType(RoomSupportersSlot)), slot);
    expect(tester.getRect(find.byType(RoomTopSupporters)), row);
    // Painted after the supporters, so on top of them.
    final stack = tester.widget<Stack>(find
        .descendant(
            of: find.byType(RoomSupportersSlot), matching: find.byType(Stack))
        .first);
    expect(stack.children.last.key, const ValueKey('room-win-slot'));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the row keeps its height with no supporters', (tester) async {
    await mount(tester, items: const [], wins: const Stream.empty());
    expect(find.byType(RoomTopSupporters), findsNothing);
    expect(tester.getSize(find.byType(RoomSupportersSlot)),
        const Size(360, RoomSupportersSlot.height));
  });
}
