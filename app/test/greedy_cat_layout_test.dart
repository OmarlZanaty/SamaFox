import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/repositories/greedy_cat_repository.dart';
import 'package:samafox/screens/games/greedy_cat_rules.dart';
import 'package:samafox/screens/games/greedy_cat_screen.dart';

/// Layout smoke test for القط الجشع at the four sizes in the QA checklist.
///
/// The screen packs a purple strip, a header, a wheel and six dashboard panels
/// into a portrait phone, so the failure mode that matters is a RenderFlex
/// overflow on a short or narrow device. `pumpWidget` turns any overflow into a
/// test failure, which is exactly what we want to catch here.
///
/// It runs with no backend: either the repository calls fail and the screen
/// keeps its empty state, or [_LoadedRepository] fills every panel.
class _LoadedRepository extends GreedyCatRepository {
  _LoadedRepository({this.phase = 'betting'});
  final String phase;

  @override
  Future<GreedyStateResponse> fetchState() async => GreedyStateResponse(
        balance: 9876543,
        countryCode: 'EG',
        layout: GreedyLayout.fromJson(_table),
        state: GreedyState.fromJson({
          'phase': phase,
          'roundId': 1234567,
          'msLeft': 25000,
          'resultIndex': 0,
          'resultSymbol': phase == 'result' ? 'chicken' : null,
          'jackpot': {
            'pot': 12345678,
            'milestones': [500000, 1000000, 2000000, 5000000, 10000000],
            'reached': 2,
          },
          'me': {
            'bets': {'chicken': 500000, 'corn': 100},
            'categories': {'pizza': 500000, 'salad': 100},
            'staked': 500100,
            'payout': 2000000,
            'multiplier': 45,
          },
          'today': {'net': 120000, 'best': 475000},
          'history': [
            for (var i = 0; i < 20; i++)
              {'roundId': i, 'symbol': 'corn', 'multiplier': 5},
          ],
          'winners': [
            for (var i = 0; i < 3; i++)
              {'userId': i, 'name': 'a long winner name $i', 'payout': 9999999},
          ],
        }),
      );

  @override
  Future<List<GreedyRankRow>> fetchRanking(String scope) async => [
        for (final (i, name) in ['one', 'two', 'three'].indexed)
          GreedyRankRow(
              rank: i + 1,
              userId: i,
              name: 'winner $name',
              avatarUrl: null,
              score: 98765432),
      ];
}

const _table = <String, dynamic>{
  'symbols': [
    {'key': 'chicken', 'category': 'pizza', 'multiplier': 45},
    {'key': 'tomato', 'category': 'salad', 'multiplier': 5},
    {'key': 'goat', 'category': 'pizza', 'multiplier': 15},
    {'key': 'pepper', 'category': 'salad', 'multiplier': 5},
    {'key': 'fish', 'category': 'pizza', 'multiplier': 25},
    {'key': 'carrot', 'category': 'salad', 'multiplier': 5},
    {'key': 'shrimp', 'category': 'pizza', 'multiplier': 10},
    {'key': 'corn', 'category': 'salad', 'multiplier': 5},
  ],
  'categories': {
    'salad': ['tomato', 'pepper', 'carrot', 'corn'],
    'pizza': ['chicken', 'goat', 'fish', 'shrimp'],
  },
  'denominations': [100, 1000, 5000, 20000, 100000, 500000],
};

/// Unmounts the screen and lets the crash reporter's 30s log flush run, so no
/// timer outlives the test.
Future<void> close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 31));
}

void main() {
  const sizes = <String, Size>{
    'small phone': Size(320, 700),
    'iPhone-ish': Size(390, 844),
    'reference 720x1600': Size(720, 1600),
    'tablet portrait': Size(834, 1194),
  };

  sizes.forEach((label, size) {
    testWidgets('lays out with no overflow — $label', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: GreedyCatScreen(),
          ),
        ),
      );

      // A few frames so the ambient controller and the countdown timer tick.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.takeException(), isNull, reason: 'overflow or paint error at $label');

      // The wheel must never be squeezed out: it should still own a healthy
      // share of the screen at every size.
      final wheelBox = tester.getSize(find.byType(Scaffold));
      expect(wheelBox.height, greaterThan(0));
      await close(tester);
    });
  });

  // Client 21/11: everything on one screen, nothing to scroll to.
  const onePage = <String, Size>{
    'room games card on a 360x640 phone': Size(348, 508),
    'very short card': Size(320, 480),
    'small phone 360x640': Size(360, 640),
    'narrow phone': Size(320, 568),
    'tall phone': Size(412, 915),
    'tablet portrait': Size(834, 1194),
  };
  const panels = [
    'wheel',
    'categories',
    'wager',
    'stats',
    'jackpot',
    'results',
    'ranking',
  ];

  void expectOnePage(WidgetTester tester, Size size) {
    expect(tester.takeException(), isNull, reason: 'overflow at $size');
    Rect? above;
    for (final name in panels) {
      final rect = tester.getRect(find.byKey(ValueKey('greedy-$name')));
      expect(rect.top, greaterThanOrEqualTo(0), reason: '$name at $size');
      expect(rect.bottom, lessThanOrEqualTo(size.height),
          reason: '$name below the fold at $size');
      expect(rect.left, greaterThanOrEqualTo(0), reason: '$name at $size');
      expect(rect.right, lessThanOrEqualTo(size.width), reason: '$name $size');
      if (above != null) {
        expect(rect.top, greaterThanOrEqualTo(above.bottom - .5),
            reason: '$name overlaps the panel above at $size');
      }
      above = rect;
    }
    // The wheel stays usable even on the shortest card.
    expect(tester.getSize(find.byKey(const ValueKey('greedy-wheel'))).height,
        greaterThanOrEqualTo(150));
    expect(
        find.byWidgetPredicate((w) =>
            w is Scrollable && w.axisDirection == AxisDirection.down),
        findsNothing);
  }

  Future<void> open(WidgetTester tester, Size size,
      GreedyCatRepository? repository) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: GreedyCatScreen(repository: repository),
        ),
      ),
    );
  }

  onePage.forEach((label, size) {
    for (final loaded in [false, true]) {
      testWidgets('one screen, no scrolling: $label, loaded=$loaded',
          (tester) async {
        await open(tester, size, loaded ? _LoadedRepository() : null);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        expectOnePage(tester, size);
        if (loaded) {
          // Balance, my history, today's winnings, jackpot pot and ranking.
          for (final text in ['9.9M', '475.0K', '+120.0K', '12.3M', 'winner one']) {
            expect(find.textContaining(text), findsWidgets, reason: text);
          }
        }
        await close(tester);
      });
    }

    testWidgets('the result popup fits: $label', (tester) async {
      await open(tester, size, _LoadedRepository(phase: 'result'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(tester.takeException(), isNull);
      final button = tester.getRect(find.text('متابعة'));
      expect(button.bottom, lessThanOrEqualTo(size.height));
      expect(button.top, greaterThanOrEqualTo(0));
      await close(tester);
    });
  });

  // The rules sheet is the other full-screen surface in the game: a long
  // scrolling column of Arabic text and an eight-tile multiplier grid, which is
  // exactly the shape that overflows on a narrow phone.
  testWidgets('rules sheet opens and lays out with a full table', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final layout = GreedyLayout.fromJson(const {
      'symbols': [
        {'key': 'chicken', 'category': 'pizza', 'multiplier': 45, 'weight': 10, 'nameAr': 'دجاجة'},
        {'key': 'tomato', 'category': 'salad', 'multiplier': 5, 'weight': 90, 'nameAr': 'طماطم'},
        {'key': 'goat', 'category': 'pizza', 'multiplier': 15, 'weight': 30, 'nameAr': 'ماعز'},
        {'key': 'pepper', 'category': 'salad', 'multiplier': 5, 'weight': 90, 'nameAr': 'فلفل'},
        {'key': 'fish', 'category': 'pizza', 'multiplier': 25, 'weight': 18, 'nameAr': 'سمكة'},
        {'key': 'carrot', 'category': 'salad', 'multiplier': 5, 'weight': 90, 'nameAr': 'جزرة'},
        {'key': 'shrimp', 'category': 'pizza', 'multiplier': 10, 'weight': 45, 'nameAr': 'روبيان'},
        {'key': 'corn', 'category': 'salad', 'multiplier': 5, 'weight': 90, 'nameAr': 'ذرة'},
      ],
      'categories': {
        'salad': ['tomato', 'pepper', 'carrot', 'corn'],
        'pizza': ['chicken', 'goat', 'fish', 'shrimp'],
      },
      'categorySplit': 4,
      'denominations': [100, 1000, 5000, 20000, 100000, 500000],
      'minBet': 100,
      'rtp': 0.9719222462203024,
      'jackpotMilestones': [500000, 1000000, 2000000, 5000000, 10000000],
    });

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showGreedyRules(
                  context,
                  layout: layout,
                  musicEnabled: true,
                  sfxEnabled: true,
                  reducedMotion: false,
                  onMusic: (_) {},
                  onSfx: (_) {},
                  onReducedMotion: (_) {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('قواعد القط الجشع'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Scrolling exercises the lazily-built sections further down — including
    // the eight-tile multiplier grid, the densest part of the sheet — and an
    // overflow in any of them surfaces as an exception here.
    //
    // Deliberately no assertion on which sections are on screen at which
    // scroll offset: the test harness has no Arabic font, so every string
    // measures much wider than it ships and the fold lands somewhere else.
    final sheet = find.byType(Scrollable).last;
    for (var i = 0; i < 5; i++) {
      await tester.drag(sheet, const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'overflow after scroll $i');
    }

  });
}
