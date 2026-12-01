// Client items re-checked in code: «وكالتي» for an admin who owns an agency,
// and the graded win cards.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/gifts/models/gift.dart';
import 'package:samafox/gifts/services/gift_socket_service.dart';
import 'package:samafox/gifts/widgets/lucky_win_banner.dart';
import 'package:samafox/models/user.dart';
import 'package:samafox/providers/auth_provider.dart';
import 'package:samafox/screens/charging_agent_screen.dart';
import 'package:samafox/widgets/room/room_win_announcement.dart';

class _Auth extends StateNotifier<AuthState> implements AuthNotifier {
  _Auth(User user) : super(AuthState(user: user, isAuthenticated: true));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Socket implements GiftSocketService {
  final wins = StreamController<LuckyRollEvent>.broadcast();
  @override
  Stream<LuckyRollEvent> get luckyWinStream => wins.stream;
  @override
  Stream<GiftSendEvent> get sentStream => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ChargingAgency _agency(int id, String name, String type) => ChargingAgency(
      id: id,
      agencyName: name,
      contactInfo: '',
      agencyImageUrl: '',
      type: type,
      status: 'approved',
      targetCoins: '0',
      earnedCoins: '0',
      createdAt: '',
      memberCount: 1,
      members: const [],
    );

Future<void> _open(WidgetTester tester,
    {required Map<int, String> mine, bool directory = false}) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final admin = User.fromJson({'id': 1, 'name': 'Admin', 'isAdmin': true});
  expect(admin.userIsAdmin, isTrue);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      authStateProvider.overrideWith((ref) => _Auth(admin)),
      myMembershipsProvider.overrideWith((ref) async => mine),
      chargingAgenciesProvider.overrideWith((ref) async => [
            _agency(1, 'My charging', 'CHARGING'),
            _agency(2, 'Other charging', 'CHARGING'),
          ]),
      hostingAgenciesProvider.overrideWith(
          (ref) async => [_agency(3, 'Other hosting', 'HOSTING')]),
    ],
    child: MaterialApp(home: ChargingAgentScreen(directory: directory)),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('an admin who owns an agency sees only it under My agency',
      (tester) async {
    await _open(tester, mine: {1: 'OWNER'});
    expect(find.text('My charging'), findsOneWidget);
    expect(find.text('Other charging'), findsNothing);
    expect(find.text('Other hosting'), findsNothing);
  });

  testWidgets('the agencies directory still lists everything', (tester) async {
    await _open(tester, mine: {1: 'OWNER'}, directory: true);
    // The directory opens on the hosting tab.
    expect(find.text('Other hosting'), findsOneWidget);
  });

  test('win card grades: up to x10, x11-99, x100 and above', () {
    expect([5, 10].map(winCardGrade), everyElement(0));
    expect([11, 15, 99].map(winCardGrade), everyElement(1));
    expect([100, 500, 10000].map(winCardGrade), everyElement(2));
    expect(winCardGrade(null), 0);
  });

  test('x11-99 and x100+ frames are really different', () {
    final radius = BorderRadius.circular(18);
    const simple = BoxDecoration(color: Colors.teal);
    final plain = winCardDecoration(0, radius, simple);
    final gold = winCardDecoration(1, radius, simple);
    final top = winCardDecoration(2, radius, simple);
    expect(plain, same(simple));
    expect(gold, isNot(top));
    expect((gold.gradient as LinearGradient).colors,
        isNot((top.gradient as LinearGradient).colors));
    expect(gold.boxShadow, isNot(top.boxShadow));
  });

  testWidgets('only x100+ gets the second gold line', (tester) async {
    for (final grade in [0, 1, 2]) {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: winCardInner(
            grade, BorderRadius.circular(18), EdgeInsets.zero, const SizedBox()),
      ));
      expect(find.byType(DecoratedBox), grade == 2 ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('the room lucky bar frames x15 and x100 differently',
      (tester) async {
    Future<List<String>> framesFor(int multiplier) async {
      final socket = _Socket();
      await tester.pumpWidget(MaterialApp(
          home: LuckyWinBanner(
              key: UniqueKey(), socket: socket, roomId: 1, myUserId: 9)));
      socket.wins.add(LuckyRollEvent(
          rollId: multiplier,
          senderId: 2,
          recipientId: 3,
          roomId: 1,
          giftCoins: 10,
          hostCoins: 1,
          multiplier: multiplier,
          payoutCoins: 10 * multiplier,
          ts: DateTime(2026)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final frames = [
        if (find
            .byWidgetPredicate((w) =>
                w is CustomPaint && '${w.painter.runtimeType}' == '_GoldWings')
            .evaluate()
            .isNotEmpty)
          'wings',
        if (find
            .byWidgetPredicate((w) => '${w.runtimeType}' == '_LuxuryFrame')
            .evaluate()
            .isNotEmpty)
          'luxury',
      ];
      await tester.pumpWidget(const SizedBox.shrink());
      await socket.wins.close();
      return frames;
    }

    expect(await framesFor(10), isEmpty);
    expect(await framesFor(15), ['wings']);
    expect(await framesFor(100), contains('luxury'));
  });
}
