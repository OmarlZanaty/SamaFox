// "The app is heavy and the phone heats up" (client 1/12): work that went on
// with nothing to see or hear. Measured on 1.0.82: the profile tab's videos
// playing under the home page, and muted loops still decoding their sound.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/services/silent_video.dart';
import 'package:samafox/widgets/ambient_clock.dart';
import 'package:samafox/widgets/product_video_layer.dart';
import 'package:samafox/widgets/profile_background.dart';
import 'package:samafox/widgets/tab_stack.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// A phone's video stack: which players exist and which are decoding.
class _Phone extends VideoPlayerPlatform {
  int opened = 0;
  final Set<int> alive = {};
  final Set<int> playing = {};
  final List<bool> mix = [];

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    alive.add(++opened);
    return opened;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    late final StreamController<VideoEvent> events;
    events = StreamController<VideoEvent>(
        onListen: () => events.add(VideoEvent(
            eventType: VideoEventType.initialized,
            size: const Size(20, 20),
            duration: const Duration(seconds: 5))),
        // Without one, cancelling never completes under the test's fake clock.
        onCancel: () async {});
    return events.stream;
  }

  @override
  Future<void> dispose(int playerId) async {
    alive.remove(playerId);
    playing.remove(playerId);
  }

  @override
  Future<void> play(int playerId) async => playing.add(playerId);

  @override
  Future<void> pause(int playerId) async => playing.remove(playerId);

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async =>
      mix.add(mixWithOthers);

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

const _clip = 'https://example.invalid/frame.mp4';

Widget _layers(int count, {String url = _clip}) => MaterialApp(
      home: Column(children: [
        for (var i = 0; i < count; i++)
          SizedBox(
              key: ValueKey(i),
              width: 40,
              height: 40,
              child: ProductVideoLayer(url: url)),
      ]),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Uint8List _box(String type, List<int> body) {
  final size = ByteData(4)..setUint32(0, 8 + body.length);
  return Uint8List.fromList(
      [...size.buffer.asUint8List(), ...type.codeUnits, ...body]);
}

Uint8List _track(String handler) => _box('trak', [
      ..._box('tkhd', List.filled(20, 0)),
      ..._box('mdia', [
        ..._box('hdlr',
            [0, 0, 0, 0, 0, 0, 0, 0, ...handler.codeUnits, 0, 0, 0, 0]),
      ]),
    ]);

void main() {
  group('silent copy', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('silent'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('drops the audio track and moves nothing else', () async {
      final video = _track('vide');
      final audio = _track('soun');
      final bytes = Uint8List.fromList([
        ..._box('ftyp', 'isom0000'.codeUnits),
        ..._box('moov', [..._box('mvhd', List.filled(12, 0)), ...video, ...audio]),
        ..._box('mdat', List.generate(64, (i) => i)),
      ]);
      final source = File('${dir.path}/a.mp4')..writeAsBytesSync(bytes);

      final silent = await silentCopy(source);

      expect(silent.path, isNot(source.path));
      expect(source.readAsBytesSync(), bytes, reason: 'a gift may share the file');
      final out = silent.readAsBytesSync();
      expect(out.length, bytes.length);
      final changed = [
        for (var i = 0; i < out.length; i++)
          if (out[i] != bytes[i]) i
      ];
      // Only the audio track's box type: "trak" to "free" (the r stays).
      final at = changed.first;
      expect(changed, [at, at + 2, at + 3]);
      expect(String.fromCharCodes(out, at, at + 4), 'free');
      expect(String.fromCharCodes(bytes, at, at + 4), 'trak');
      // It is the second track, the audio one.
      expect(String.fromCharCodes(out).indexOf('trak'), lessThan(at));
      expect(String.fromCharCodes(out, at).contains('soun'), isTrue);

      // Asked again (and twice at once): the same file, still whole.
      final again = await Future.wait([silentCopy(source), silentCopy(source)]);
      expect(again.map((f) => f.path).toSet(), {silent.path});
      expect(silent.readAsBytesSync(), out);
    });

    test('forgets the copies of clips the cache has evicted', () async {
      List<int> clip() => _box('moov', [..._track('vide'), ..._track('soun')]);
      final old = File('${dir.path}/old.mp4')..writeAsBytesSync(clip());
      final copy = await silentCopy(old);
      old.deleteSync();
      await silentCopy(File('${dir.path}/new.mp4')..writeAsBytesSync(clip()));
      expect(copy.existsSync(), isFalse);
      expect(dir.listSync(), hasLength(2));
    });

    test('leaves a clip without sound, or not an MP4, as it is', () async {
      final mute = File('${dir.path}/b.mp4')
        ..writeAsBytesSync(_box('moov', _track('vide')));
      final other = File('${dir.path}/c.webm')
        ..writeAsBytesSync(List.generate(200, (i) => (i * 37) % 256));
      expect((await silentCopy(mute)).path, mute.path);
      expect((await silentCopy(other)).path, other.path);
      expect((await silentCopy(File('${dir.path}/gone.mp4'))).path,
          endsWith('gone.mp4'));
      expect(dir.listSync(), hasLength(2));
    });

    test('finds the sound behind a 64-bit mdat (moov at the end)', () async {
      // Not "faststart": the media data first, with a 64-bit size header.
      final payload = List.generate(40, (i) => i);
      final size64 = ByteData(8)..setUint64(0, 16 + payload.length);
      final mdat = [0, 0, 0, 1, ...'mdat'.codeUnits,
          ...size64.buffer.asUint8List(), ...payload];
      final bytes = Uint8List.fromList([
        ..._box('ftyp', 'isom0000'.codeUnits),
        ...mdat,
        ..._box('moov', [..._track('vide'), ..._track('soun')]),
      ]);
      final source = File('${dir.path}/late.mp4')..writeAsBytesSync(bytes);
      final out = (await silentCopy(source)).readAsBytesSync();
      expect(out.length, bytes.length);
      expect(String.fromCharCodes(out).contains('free'), isTrue);
      expect('trak'.allMatches(String.fromCharCodes(out)).length, 1);
    });

    test('a cut-off file (moov incomplete) is played as it is', () async {
      final whole = [
        ..._box('ftyp', 'isom0000'.codeUnits),
        ..._box('moov', [..._track('vide'), ..._track('soun')]),
      ];
      final source = File('${dir.path}/cut.mp4')
        ..writeAsBytesSync(whole.sublist(0, whole.length - 10));
      expect((await silentCopy(source)).path, source.path);
      expect(dir.listSync(), hasLength(1));
    });
  });

  group('decoration players', () {
    late _Phone phone;
    final onDisk = decorFileOf;
    setUp(() {
      phone = _Phone();
      VideoPlayerPlatform.instance = phone;
      // No disk cache in tests: the clip is streamed.
      decorFileOf = (_) => Future<File>.error('no cache');
    });
    tearDown(() => decorFileOf = onDisk);

    testWidgets('one decoder per clip, freed with its last wearer',
        (tester) async {
      await tester.pumpWidget(_layers(3));
      await _settle(tester);
      expect(phone.opened, 1);
      expect(phone.playing, hasLength(1));
      expect(ProductVideoLayer.activeCount, 1);
      expect(phone.mix, everyElement(isTrue),
          reason: 'a decoration never takes the audio focus');

      await tester.pumpWidget(_layers(1));
      await _settle(tester);
      expect(phone.alive, hasLength(1));
      expect(phone.playing, hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      expect(phone.alive, isEmpty);
      expect(ProductVideoLayer.activeCount, 0);
    });

    testWidgets('a hidden tab opens no player; a left one stops decoding',
        (tester) async {
      Widget tabs(int index) => MaterialApp(
            home: TabStack(index: index, children: const [
              SizedBox.expand(),
              Column(children: [
                SizedBox(
                    width: 40, height: 40, child: ProductVideoLayer(url: _clip)),
                SizedBox(
                    width: 40,
                    height: 40,
                    child: ProfileBackground(
                        url: 'https://example.invalid/bg.mp4', isVideo: true)),
              ]),
            ]),
          );

      // Fresh start on the home tab: nothing of the profile tab is decoded.
      await tester.pumpWidget(tabs(0));
      await _settle(tester);
      expect(phone.opened, 0);

      await tester.pumpWidget(tabs(1));
      await _settle(tester);
      expect(phone.playing, hasLength(2));

      await tester.pumpWidget(tabs(0));
      await _settle(tester);
      expect(phone.playing, isEmpty);

      await tester.pumpWidget(tabs(1));
      await _settle(tester);
      expect(phone.playing, hasLength(2));
      expect(phone.opened, 2, reason: 'resumed, not recreated');

      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
      expect(phone.alive, isEmpty);
    });

    testWidgets('coming back from the background does not wake covered clips',
        (tester) async {
      Widget page(bool seen) => MaterialApp(
          home: TickerMode(
              enabled: seen,
              child: const SizedBox(
                  width: 40, height: 40, child: ProductVideoLayer(url: _clip))));
      await tester.pumpWidget(page(true));
      await _settle(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // Covered while in the background; the plugin restarts it on return.
      await tester.pumpWidget(page(false));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      expect(phone.playing, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);
    });
  });

  testWidgets('clocks started apart still ask for the same frames',
      (tester) async {
    final instants = <DateTime>{};
    final clocks = <AmbientClock>[];
    final ticks = <int>[0, 0, 0, 0];
    for (var i = 0; i < 4; i++) {
      final every = i == 3 ? 2 : 1;
      final clock = AmbientClock(step: AmbientClock.period * every);
      clock.addListener(() {
        ticks[i]++;
        instants.add(tester.binding.clock.now());
      });
      clock.wanted = true;
      clocks.add(clock);
      await tester.pump(const Duration(milliseconds: 7));
    }
    instants.clear();
    ticks.fillRange(0, 4, 0);
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(instants.length, inInclusiveRange(29, 31));
    expect(ticks.take(3), everyElement(inInclusiveRange(29, 31)));
    expect(ticks[3], inInclusiveRange(14, 16));
    for (final clock in clocks) {
      clock.dispose();
    }
  });
}
