import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import '../widgets/app_network_image.dart';

/// إطار تزيين الصفحة الشخصية.
///
/// The client's spec: *"الاطار ده عباره عن مربع فارغ من النصف وله زينه وزخرفه،
/// منه صوره ومنه فيديو. المطلوب يكون علي حدود الصفحه الشخصيه ولا يغطي علي شئ من
/// الصفحه الشخصيه — يعني نفس نظام الاطار علي الحدود"*.
///
/// So this is drawn edge-to-edge ON TOP of the page, but it must never eat a
/// tap or hide content:
///   • [IgnorePointer] — every button underneath keeps working;
///   • `BoxFit.fill` — the artwork is stretched to the page's exact border, not
///     cropped, so its decorated corners land on the corners;
///   • the middle of the artwork is expected to be transparent — that is what
///     makes it a frame rather than a wallpaper. A product whose middle is
///     opaque would hide the page, which is a fault of the upload, not of this
///     widget, and the dashboard preview shows exactly what will render.
class ProfileDecorFrame extends StatefulWidget {
  const ProfileDecorFrame({
    super.key,
    required this.url,
    required this.isVideo,
  });

  final String url;
  final bool isVideo;

  @override
  State<ProfileDecorFrame> createState() => _ProfileDecorFrameState();
}

class _ProfileDecorFrameState extends State<ProfileDecorFrame> {
  VideoPlayerController? _controller;
  bool _ready = false;
  int _videoGeneration = 0;

  /// False while another page covers this one: the clip stops decoding.
  bool _onScreen = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onScreen = TickerMode.of(context);
    if (onScreen == _onScreen) return;
    _onScreen = onScreen;
    final controller = _controller;
    if (controller == null || !_ready) return;
    onScreen ? controller.play() : controller.pause();
  }

  @override
  void initState() {
    super.initState();
    if (widget.isVideo) _initVideo();
  }

  @override
  void didUpdateWidget(covariant ProfileDecorFrame old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url || old.isVideo != widget.isVideo) {
      _videoGeneration++;
      _controller?.dispose();
      _controller = null;
      _ready = false;
      if (widget.isVideo) _initVideo();
    }
  }

  Future<void> _initVideo() async {
    final generation = ++_videoGeneration;
    final url = widget.url;
    try {
      // Decoration must never fight the room's voice or a background clip.
      final options = VideoPlayerOptions(mixWithOthers: true);
      VideoPlayerController c;
      try {
        final cached = await DefaultCacheManager().getSingleFile(url);
        c = VideoPlayerController.file(cached, videoPlayerOptions: options);
      } catch (_) {
        c = VideoPlayerController.networkUrl(
          Uri.parse(url), videoPlayerOptions: options);
      }
      if (!mounted || generation != _videoGeneration) {
        await c.dispose();
        return;
      }
      _controller = c;
      await c.initialize();
      await c.setVolume(0);
      await c.setLooping(true);
      if (!mounted || generation != _videoGeneration) return;
      setState(() => _ready = true);
      if (_onScreen) await c.play();
    } catch (_) {
      // A broken clip simply leaves the page undecorated.
      if (mounted && generation == _videoGeneration) {
        setState(() => _ready = false);
      }
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget art;
    if (widget.isVideo) {
      final c = _controller;
      if (c == null || !_ready) return const SizedBox.shrink();
      art = SizedBox.expand(
        child: FittedBox(
          // A frame clip is stretched to the border like a still one; cropping
          // it would push its corners off screen.
          fit: BoxFit.fill,
          child: SizedBox(
            width: c.value.size.width,
            height: c.value.size.height,
            child: VideoPlayer(c),
          ),
        ),
      );
    } else {
      art = AppNetworkImage(
        widget.url,
        fit: BoxFit.fill,
        // gif / webp animate on their own through this widget.
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      );
    }

    return IgnorePointer(child: art);
  }
}
