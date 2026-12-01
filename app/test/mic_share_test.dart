// Handing the microphone to another app (a WhatsApp voice note recorded while
// on a mic came out silent). The platform side needs a real phone; the
// decisions are tested here.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/services/mic_share.dart';

const _mic = 1; // AudioSource.MIC
const _voice = OtherRecorderDetector.voiceCommunication;

RecordingInfo _rec(int source, int session) =>
    RecordingInfo(source: source, session: session);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('who is recording', () {
    test('our own capture alone is nobody else', () {
      expect(OtherRecorderDetector().update([_rec(_voice, 10)]), isFalse);
    });

    test('a voice note next to our capture, then after we let go', () {
      final d = OtherRecorderDetector()..update([_rec(_voice, 10)]);
      expect(d.update([_rec(_voice, 10), _rec(_mic, 20)]), isTrue);
      expect(d.update([_rec(_mic, 20)]), isTrue);
      expect(d.update(const []), isFalse);
    });

    test('a muted user holds no capture: the voice note is still seen', () {
      expect(OtherRecorderDetector().update([_rec(_mic, 20)]), isTrue);
    });

    test('an app recording with the call source is told apart by session', () {
      final d = OtherRecorderDetector()..update([_rec(_voice, 10)]);
      expect(d.update([_rec(_voice, 10), _rec(_voice, 30)]), isTrue);
      expect(d.update([_rec(_voice, 30)]), isTrue);
      expect(d.update(const []), isFalse);
      // Our capture coming back is a new session on its own: not "another app".
      expect(d.update([_rec(_voice, 11)]), isFalse);
    });

    test('our capture restarting is not another app', () {
      final d = OtherRecorderDetector()..update([_rec(_voice, 10)]);
      expect(d.update(const []), isFalse);
      expect(d.update([_rec(_voice, 12)]), isFalse);
    });
  });

  group('when the call mode is given up', () {
    bool released({
      bool others = false,
      bool backgrounded = false,
      bool onMic = true,
      bool muted = false,
    }) =>
        MicShare.releaseCallMode(
          othersRecording: others,
          backgrounded: backgrounded,
          onMic: onMic,
          muted: muted,
        );

    test('another app recording: always, muted or not, on a mic or not', () {
      for (final muted in [true, false]) {
        for (final onMic in [true, false]) {
          expect(released(others: true, muted: muted, onMic: onMic), isTrue);
        }
      }
    });

    test('muted speaker who left the app: without waiting to detect', () {
      expect(released(backgrounded: true, muted: true), isTrue);
    });

    test('a live speaker in the background keeps talking to the room', () {
      expect(released(backgrounded: true), isFalse);
    });

    test('in the room on screen: kept', () {
      expect(released(muted: true), isFalse);
      expect(released(), isFalse);
    });
  });

  test('native reports reach the engine once per change', () async {
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MicShare.channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(MicShare.channel, null));

    final seen = <bool>[];
    final owner = Object();
    MicShare.instance.watch(owner, (others) async => seen.add(others));

    Future<void> report(List<List<int>> recordings) =>
        messenger.handlePlatformMessage(
          MicShare.channel.name,
          const StandardMethodCodec()
              .encodeMethodCall(MethodCall('recordings', {
            'mode': 3,
            'recordings': [
              for (final r in recordings)
                {'source': r[0], 'session': r[1], 'silenced': false},
            ],
          })),
          (_) {},
        );

    await report([
      [_voice, 10]
    ]);
    await report([
      [_voice, 10],
      [_mic, 20]
    ]);
    await report([
      [_mic, 20]
    ]);
    await report(const []);
    expect(seen, [true, false]);

    // Another engine's late unwatch must not detach the current one.
    MicShare.instance.unwatch(Object());
    await report([
      [_mic, 21]
    ]);
    expect(seen, [true, false, true]);

    MicShare.instance.unwatch(owner);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['watch', 'unwatch']);
  });
}
