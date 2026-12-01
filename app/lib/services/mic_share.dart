import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'crash_reporter.dart';

/// One recording running on the phone, as Android reports it (every app's,
/// ours included; the screen recorder's own captures are left out natively).
class RecordingInfo {
  const RecordingInfo(
      {required this.source, required this.session, this.silenced = false});

  /// `MediaRecorder.AudioSource`.
  final int source;
  final int session;

  /// Android is feeding this recorder silence (API 29+).
  final bool silenced;

  static List<RecordingInfo> parse(Object? raw) => [
        if (raw is List)
          for (final e in raw)
            if (e is Map)
              RecordingInfo(
                source: (e['source'] as num?)?.toInt() ?? 0,
                session: (e['session'] as num?)?.toInt() ?? 0,
                silenced: e['silenced'] == true,
              ),
      ];
}

/// Is any app other than us recording right now?
class OtherRecorderDetector {
  /// `AudioSource.VOICE_COMMUNICATION`, which is what our own capture uses.
  static const int voiceCommunication = 7;

  Set<int> _voiceBefore = <int>{};
  final Set<int> _foreignVoice = <int>{};

  void reset() {
    _voiceBefore = <int>{};
    _foreignVoice.clear();
  }

  /// Any other source is someone else. Another app recording with OUR source
  /// is recognised as the session that appears next to the one already there.
  bool update(List<RecordingInfo> recordings) {
    final voice = {
      for (final r in recordings)
        if (r.source == voiceCommunication) r.session
    };
    if (voice.length >= 2 && _voiceBefore.isNotEmpty) {
      _foreignVoice.addAll(voice.difference(_voiceBefore));
    }
    _foreignVoice.retainAll(voice);
    _voiceBefore = voice;
    return _foreignVoice.isNotEmpty ||
        recordings.any((r) => r.source != voiceCommunication);
  }
}

/// Sharing the microphone with other apps (a WhatsApp voice note).
///
/// Android gives the microphone to ONE app. While we hold the phone in call
/// mode, or keep a call capture open (muted or not), that app is us and the
/// other one records silence. So both have to be let go.
class MicShare {
  MicShare._();
  static final MicShare instance = MicShare._();

  static const MethodChannel channel = MethodChannel('samafox/mic_share');

  final OtherRecorderDetector _detector = OtherRecorderDetector();
  bool _others = false;
  Object? _owner;

  /// Whether the call mode must be given up. Pure, so the rule is testable.
  ///
  /// A muted speaker who left the app releases it without waiting to detect
  /// anything: recording a voice note elsewhere starts with leaving the app.
  static bool releaseCallMode({
    required bool othersRecording,
    required bool backgrounded,
    required bool onMic,
    required bool muted,
  }) =>
      othersRecording || (backgrounded && onMic && muted);

  /// [onChange] fires when another app starts or stops recording.
  void watch(Object owner, Future<void> Function(bool others) onChange) {
    _owner = owner;
    _others = false;
    _detector.reset();
    channel.setMethodCallHandler((call) async {
      if (call.method != 'recordings') return null;
      final args = call.arguments is Map ? call.arguments as Map : const {};
      final list = RecordingInfo.parse(args['recordings']);
      // What a real-device report needs: who records, in which audio mode,
      // and whether Android is muting them.
      CrashReporter.breadcrumb('recordings mode=${args['mode']} '
          '${list.map((r) => '${r.source}${r.silenced ? '!' : ''}').join(',')}');
      final others = _detector.update(list);
      if (others == _others) return null;
      _others = others;
      await onChange(others);
      return null;
    });
    unawaited(_invoke('watch'));
  }

  void unwatch(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _others = false;
    _detector.reset();
    channel.setMethodCallHandler(null);
    unawaited(_invoke('unwatch'));
  }

  /// Drop (true) or take back (false) the phone's call mode. Idempotent.
  Future<void> setCallModeReleased(bool released) =>
      _invoke(released ? 'yieldCommunication' : 'restoreCommunication');

  Future<void> _invoke(String method) async {
    try {
      await channel.invokeMethod<void>(method);
    } catch (e) {
      debugPrint('mic share $method failed: $e');
    }
  }
}
