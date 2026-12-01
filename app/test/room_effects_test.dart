// "Gift and entrance effects do not show on some phones" (client 28/11).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/gifts/models/gift.dart';
import 'package:samafox/gifts/services/gift_socket_service.dart';
import 'package:samafox/widgets/room/room_gift_animation_overlay.dart';
import 'package:samafox/widgets/room/room_sound_settings.dart';
import 'package:samafox/widgets/room/room_video_gift_player.dart';
import 'package:samafox/gifts/widgets/svg_css_gift_player.dart';
import 'package:samafox/widgets/app_network_image.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

/// A phone whose WebView starts but fails to load anything.
class _BrokenWebView extends WebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(
          PlatformWebViewControllerCreationParams params) =>
      _BrokenWebViewController(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
          PlatformWebViewWidgetCreationParams params) =>
      _BlankWebViewWidget(params);
}

class _BrokenWebViewController extends PlatformWebViewController {
  _BrokenWebViewController(super.params) : super.implementation();

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) =>
      Future<void>.error(PlatformException(code: 'WebViewError'));
}

class _BlankWebViewWidget extends PlatformWebViewWidget {
  _BlankWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// A phone's video stack: counts the decoders opened and closed.
class _Phone extends VideoPlayerPlatform {
  _Phone({required this.broken});
  final bool broken;
  int opened = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    opened++;
    if (broken) throw PlatformException(code: 'VideoError', message: 'no decoder');
    return opened;
  }

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => const Stream.empty();
}

Widget _room(Widget child) => MaterialApp(
    home: RoomSoundScope(
        settings: RoomSoundSettings(1, poll: false), child: child));

const _videoGift = Gift(
  id: 'g1',
  name: 'Car',
  iconUrl: '',
  format: GiftFormat.video,
  animationUrl: 'https://example.invalid/car.mp4',
  coinCost: 10,
  tier: GiftTier.medium,
  animationMs: 3000,
);

class _Socket implements GiftSocketService {
  final sent = StreamController<GiftSendEvent>.broadcast();

  @override
  Stream<GiftSendEvent> get sentStream => sent.stream;

  @override
  void bind() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('an animated gift whose WebView fails shows its picture',
      (tester) async {
    WebViewPlatform.instance = _BrokenWebView();
    var done = false;
    await tester.pumpWidget(MaterialApp(
      home: SvgCssGiftPlayer(
        gift: const Gift(
          id: 'g3',
          name: 'Heart',
          iconUrl: '',
          format: GiftFormat.svgCss,
          animationHtml: '<svg></svg>',
          coinCost: 10,
          tier: GiftTier.medium,
          animationMs: 1000,
        ),
        onComplete: () => done = true,
      ),
    ));
    await tester.pump();
    expect(find.byType(AppNetworkImage), findsOneWidget);
    expect(done, isFalse);
    await tester.pump(const Duration(milliseconds: 1600));
    expect(done, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 40));
  });

  testWidgets('a clip replaced while still downloading opens no decoder',
      (tester) async {
    final phone = _Phone(broken: false);
    VideoPlayerPlatform.instance = phone;
    await tester.pumpWidget(
        _room(VideoGiftPlayer(gift: _videoGift, onComplete: () {})));
    // The next gift takes the screen before the file arrived.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 40));
    expect(phone.opened, 0);
  });

  testWidgets('a clip this phone cannot play still shows the gift',
      (tester) async {
    VideoPlayerPlatform.instance = _Phone(broken: true);
    var done = false;
    await tester.pumpWidget(_room(
        VideoGiftPlayer(gift: _videoGift, onComplete: () => done = true)));
    // Download patience, then the decoder refuses.
    for (var i = 0; i < 16 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(TweenAnimationBuilder<double>), findsOneWidget);
    expect(done, isFalse);
    await tester.pump(VideoGiftPlayer.stillFallback);
    expect(done, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 40));
  });

  testWidgets('"remove animations" does not cut a gift flight to a flash',
      (tester) async {
    for (final name in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global']) {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final socket = _Socket();
    addTearDown(socket.sent.close);
    await tester.pumpWidget(_room(GiftAnimationOverlay(
        socket: socket, resolvePosition: (_) => const Offset(40, 40))));
    Finder flights() => find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_FlightWidget');
    socket.sent.add(GiftSendEvent(
      transactionId: 't1',
      senderId: 1,
      recipientId: 2,
      quantity: 1,
      totalCoins: 10,
      comboCount: 1,
      broadcast: false,
      gift: const Gift(
        id: 'g2',
        name: 'Rose',
        iconUrl: '',
        format: GiftFormat.svgCss,
        coinCost: 10,
        tier: GiftTier.medium,
        animationMs: 3000,
      ),
      ts: DateTime(2026),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(flights(), findsOneWidget);
    // A shortened flight (5% of 2.3 s) would be long gone here.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(flights(), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(flights(), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 40));
  });

  group('video gifts', () {
    late _Socket socket;
    var sent = 0;

    Future<void> mount(WidgetTester tester) async {
      for (final name in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global']) {
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
      }
      // No decoder: every clip ends through the still-picture fallback.
      VideoPlayerPlatform.instance = _Phone(broken: true);
      socket = _Socket();
      addTearDown(socket.sent.close);
      await tester.pumpWidget(_room(GiftAnimationOverlay(
          socket: socket, resolvePosition: (_) => Offset.zero)));
    }

    void send(int sender, {String gift = 'g1', int to = 2, int quantity = 1,
        bool lucky = false}) {
      socket.sent.add(GiftSendEvent(
        transactionId: 't${++sent}',
        senderId: sender,
        recipientId: to,
        quantity: quantity,
        totalCoins: 10,
        comboCount: 1,
        broadcast: false,
        sender: GiftUser(id: sender, name: 's$sender'),
        recipient: GiftUser(id: to, name: 'r$to'),
        gift: Gift(
          id: gift,
          name: 'Car',
          iconUrl: '',
          format: GiftFormat.video,
          animationUrl: 'https://example.invalid/$gift.mp4',
          coinCost: 10,
          tier: GiftTier.medium,
          animationMs: 3000,
          isLucky: lucky,
        ),
        ts: DateTime(2026),
      ));
    }

    /// The line under the clip on screen, null when no clip is up.
    String? caption(WidgetTester tester) {
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .where((t) => t.startsWith('s'))
          .toList();
      expect(find.byType(VideoGiftPlayer).evaluate().length, lessThanOrEqualTo(1));
      return texts.isEmpty ? null : texts.single;
    }

    /// Every caption in the order it took the screen.
    Future<List<String>> playAll(WidgetTester tester) async {
      final seen = <String>[];
      for (var i = 0; i < 600; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        final now = caption(tester);
        if (now != null && (seen.isEmpty || seen.last != now)) seen.add(now);
      }
      return seen;
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 90));
    }

    testWidgets('a second one waits, it does not cut off the first',
        (tester) async {
      await mount(tester);
      send(1);
      await tester.pump();
      final first = tester.state(find.byType(VideoGiftPlayer));
      send(3, gift: 'g2');
      await tester.pump();
      expect(tester.state(find.byType(VideoGiftPlayer)), same(first));
      expect(await playAll(tester), ['s1 أرسل Car إلى r2', 's3 أرسل Car إلى r2']);
      expect(find.byType(VideoGiftPlayer), findsNothing);
      await close(tester);
    });

    testWidgets('a combo waits as one play with its count', (tester) async {
      await mount(tester);
      for (var i = 0; i < 6; i++) {
        send(1);
      }
      await tester.pump();
      expect(await playAll(tester),
          ['s1 أرسل Car إلى r2', 's1 أرسل ×5 Car إلى r2']);
      await close(tester);
    });

    testWidgets('one send to several mics plays once', (tester) async {
      await mount(tester);
      for (final mic in [2, 4, 5]) {
        send(1, to: mic);
      }
      await tester.pump();
      expect(await playAll(tester), ['s1 أرسل Car إلى r2، r4، r5']);
      await close(tester);
    });

    testWidgets('the waiting line is bounded', (tester) async {
      await mount(tester);
      for (var sender = 1; sender <= 40; sender++) {
        send(sender);
      }
      await tester.pump();
      final seen = await playAll(tester);
      // The one on screen plus the newest 12.
      expect(seen.map((c) => c.split(' ').first),
          ['s1', for (var i = 29; i <= 40; i++) 's$i']);
      await close(tester);
    });

    testWidgets('lucky takes over lucky only, as before', (tester) async {
      await mount(tester);
      send(1, lucky: true);
      await tester.pump();
      send(3, lucky: true);
      await tester.pump();
      expect(caption(tester), startsWith('s3'));
      send(4, gift: 'g2');
      await tester.pump();
      send(5, lucky: true);
      await tester.pump();
      expect(caption(tester), startsWith('s3'),
          reason: 'a paid gift is waiting: the lucky hit joins the line');
      expect((await playAll(tester)).map((c) => c.split(' ').first),
          ['s3', 's4', 's5']);
      await close(tester);
    });
  });
}
