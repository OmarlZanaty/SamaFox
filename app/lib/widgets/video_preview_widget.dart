import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/silent_video.dart';

class VideoPreview extends StatefulWidget {
  final String url;

  const VideoPreview({super.key, required this.url});

  @override
  State<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<VideoPreview> {
  VideoPlayerController? _controller;
  bool isReady = false;
  bool _disposed = false;

  /// False under a covering page: the clip stops decoding.
  bool _onScreen = true;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onScreen = TickerMode.of(context);
    if (onScreen == _onScreen) return;
    _onScreen = onScreen;
    if (!isReady) return;
    onScreen ? _controller?.play() : _controller?.pause();
  }

  Future<void> _open() async {
    // Cached file first: a second look at the same clip costs no download.
    final controller = await decorController(widget.url);
    if (_disposed) {
      controller.dispose();
      return;
    }
    _controller = controller;
    try {
      await controller.setLooping(true);
      await controller.setVolume(0);
      await controller.initialize();
      if (_disposed) return;
      setState(() => isReady = true);
      if (_onScreen) await controller.play();
    } catch (e) {
      // A clip this device's decoder refuses (seen as MediaCodecVideoRenderer
      // errors on some phones) is a blank preview, not an uncaught error
      // reported as a crash.
      debugPrint('[VideoPreview] cannot play ${widget.url}: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (!isReady || controller == null) {
      return const ColoredBox(color: Color(0xFF14102B));
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: controller.value.aspectRatio,
        child: VideoPlayer(controller),
      ),
    );
  }
}
