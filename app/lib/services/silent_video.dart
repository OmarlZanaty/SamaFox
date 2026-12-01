import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:video_player/video_player.dart';

/// Players for DECORATIONS: frames, bubbles, banners, page backgrounds. Never
/// for gifts or entrances, whose sound has to be heard.
///
/// Volume 0 does not stop the phone decoding a clip's sound: every muted loop
/// still ran an AAC decoder and an AudioTrack for as long as it was on screen
/// (measured on a Redmi Note 9S: four of each on the home page). So a
/// decoration plays a copy of the file that has no audio track at all.

/// Where the clip behind [url] is on disk.
@visibleForTesting
Future<File> Function(String url) decorFileOf =
    (url) => DefaultCacheManager().getSingleFile(url);

/// A controller for the muted loop at [url]: the silent disk copy, or the
/// stream itself when it cannot be downloaded.
///
/// `mixWithOthers`: a decoration must never take the audio focus from the
/// room's voice or from the user's own music.
Future<VideoPlayerController> decorController(String url) async {
  final options = VideoPlayerOptions(mixWithOthers: true);
  try {
    final file = await silentCopy(await decorFileOf(url));
    return VideoPlayerController.file(file, videoPlayerOptions: options);
  } catch (_) {
    return VideoPlayerController.networkUrl(Uri.parse(url),
        videoPlayerOptions: options);
  }
}

final Map<String, Future<File>> _making = {};

/// [source] without its sound, written beside it. Returns [source] itself when
/// there is nothing to remove, when it is not an MP4/MOV file, or on any error.
Future<File> silentCopy(File source) =>
    _making[source.path] ??= _silentCopy(source).whenComplete(() {
      // A block body: returning the removed future would make it wait on itself.
      _making.remove(source.path);
    });

Future<File> _silentCopy(File source) async {
  try {
    final tracks = await _audioTrackTypes(source);
    if (tracks.isEmpty) return source;
    final target = File('${source.path}.silent.mp4');
    if (await target.exists() &&
        await target.length() == await source.length() &&
        !(await target.lastModified())
            .isBefore(await source.lastModified())) {
      return target;
    }
    await _dropOrphans(source.parent);
    // Patched under another name first: a half-written file is never played.
    final part = await source.copy('${target.path}.part');
    final out = await part.open(mode: FileMode.append);
    try {
      // The audio `trak` box is renamed to `free`, which every player skips.
      // Nothing moves, so the video's sample offsets stay right.
      for (final at in tracks) {
        await out.setPosition(at);
        await out.writeFrom(ascii.encode('free'));
      }
    } finally {
      await out.close();
    }
    if (await part.length() != await source.length()) return source;
    if (await target.exists()) await target.delete();
    return await part.rename(target.path);
  } catch (e) {
    debugPrint('[silentCopy] ${source.path}: $e');
    return source;
  }
}

/// The cache evicts its files without knowing about the copies beside them.
Future<void> _dropOrphans(Directory dir) async {
  const suffix = '.silent.mp4';
  try {
    await for (final entry in dir.list()) {
      final path = entry.path;
      if (entry is! File || !path.endsWith(suffix)) continue;
      final original = path.substring(0, path.length - suffix.length);
      if (!await File(original).exists()) await entry.delete();
    }
  } catch (e) {
    debugPrint('[silentCopy] tidy: $e');
  }
}

class _Box {
  const _Box(this.type, this.start, this.body, this.end);
  final String type;
  final int start;
  final int body;
  final int end;
}

/// The MP4 boxes lying between [from] and [to].
Future<List<_Box>> _boxes(RandomAccessFile file, int from, int to) async {
  final out = <_Box>[];
  var at = from;
  while (at + 8 <= to) {
    await file.setPosition(at);
    final head = await file.read(16);
    if (head.length < 8) break;
    final data = ByteData.sublistView(Uint8List.fromList(head));
    var size = data.getUint32(0);
    var header = 8;
    if (size == 1) {
      if (head.length < 16) break;
      size = data.getUint64(8);
      header = 16;
    } else if (size == 0) {
      size = to - at;
    }
    if (size < header || size > to - at) break;
    out.add(_Box(String.fromCharCodes(head, 4, 8), at, at + header, at + size));
    at += size;
  }
  return out;
}

/// File offsets of the type field of every audio `trak` box.
Future<List<int>> _audioTrackTypes(File source) async {
  final file = await source.open();
  try {
    final found = <int>[];
    for (final moov in await _boxes(file, 0, await file.length())) {
      if (moov.type != 'moov') continue;
      for (final trak in await _boxes(file, moov.body, moov.end)) {
        if (trak.type != 'trak') continue;
        for (final mdia in await _boxes(file, trak.body, trak.end)) {
          if (mdia.type != 'mdia') continue;
          for (final hdlr in await _boxes(file, mdia.body, mdia.end)) {
            if (hdlr.type != 'hdlr' || hdlr.body + 12 > hdlr.end) continue;
            // version/flags (4), pre_defined (4), then the handler type.
            await file.setPosition(hdlr.body + 8);
            if (String.fromCharCodes(await file.read(4)) == 'soun') {
              found.add(trak.start + 4);
            }
          }
        }
      }
    }
    return found;
  } finally {
    await file.close();
  }
}
