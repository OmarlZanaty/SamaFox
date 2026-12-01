import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:video_player/video_player.dart';

import '../services/device_tier.dart';
import '../services/memory_guard.dart';

/// D5 — "جميع المنتجات اضيف (صوره- فيديو)".
///
/// The upload endpoint has accepted a video for every product type since
/// 2026-08-23, and the store sells them, but three of the places a product is
/// actually WORN only ever drew an image: the avatar frame, the chat bubble and
/// the entrance banner. A bought video frame resolved to a raster load, failed,
/// and fell through to `SizedBox.shrink()` — the user paid and saw nothing.
///
/// This is the missing renderer. Deliberately small:
///  • muted always. These play in a voice room; a frame with a soundtrack would
///    fight the call, and every one of them would play at once.
///  • looping, because a worn product is permanent — it is not an event.
///  • nothing on screen until the first frame is ready, and nothing on failure,
///    so a bad file degrades to the pre-existing "no decoration" look instead
///    of a spinner or a black box sitting on someone's avatar.
///  • no controls, no gestures — it is decoration and must never eat a tap.
class ProductVideoLayer extends StatefulWidget {
  const ProductVideoLayer({
    super.key,
    required this.url,
    this.fit = BoxFit.contain,
  });

  final String url;
  final BoxFit fit;

  /// Decoders held right now by all product videos, for the memory breadcrumb.
  static int get activeCount => _ProductVideoLayerState._active;

  @override
  State<ProductVideoLayer> createState() => _ProductVideoLayerState();
}

/// Is this product file a clip rather than a picture?
///
/// Extension-based on purpose: the URL is all the wearing widgets are given —
/// the product's mime type is known to the upload endpoint and to nobody else.
/// A query string is stripped first, since signed URLs carry one.
bool isProductVideoUrl(String? url) {
  if (url == null) return false;
  final path = url.split('?').first.toLowerCase();
  return path.endsWith('.mp4') ||
      path.endsWith('.webm') ||
      path.endsWith('.mov') ||
      path.endsWith('.m4v');
}

class _ProductVideoLayerState extends State<ProductVideoLayer> {
  VideoPlayerController? _controller;
  bool _ready = false;

  /// Decoders held right now by ALL product videos (frames, bubbles, banners).
  ///
  /// Each one is a separate player with its own hardware decoder, and nothing
  /// limited how many a room could open: every video frame on a seat, every
  /// video chat bubble on screen. سجل العملاء (2026-09-24) showed the app at
  /// 700 MB – 1.2 GB on mid-range phones and 26 sessions killed by the OS. Past
  /// the cap a decoration simply does not play — the same "no decoration" look
  /// as a clip that fails to load — until a slot frees up.
  ///
  /// 29/09: rooms still sat at 1–1.7 GB of graphics memory on 1.0.41 (Xiaomi,
  /// realme, Samsung A13). Each of these players holds a hardware decoder plus
  /// its frame buffers at the clip's own resolution — often 1080x1920 for a
  /// thing drawn a few dozen pixels wide — so three is the ceiling now, and
  /// one on a 2–4 GB phone (05/10, see [DeviceTier]), none under 3 GB (10/10).
  static int get _maxActive => DeviceTier.ultraLite ? 0 : DeviceTier.lite ? 1 : 3;
  static int _active = 0;

  bool _holdsSlot = false;

  /// False while another page covers this one: nobody can see the clip, so it
  /// stops decoding until the page is back.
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

  void _releaseSlot() {
    if (_holdsSlot) {
      _holdsSlot = false;
      _active--;
    }
  }

  @override
  void initState() {
    super.initState();
    MemoryGuard.pressure.addListener(_onMemoryPressure);
    _open();
  }

  /// The phone is short of memory: give the decoder back and show nothing,
  /// like a clip past the cap. It plays again when this layer is rebuilt for
  /// another clip or mounted anew.
  void _onMemoryPressure() {
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    _releaseSlot();
    if (mounted) setState(() => _ready = false);
    // After the frame that drops the VideoPlayer, not under it (see the seat
    // effect release in RoomScreen).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 500), controller.dispose);
    });
  }

  @override
  void didUpdateWidget(covariant ProductVideoLayer old) {
    super.didUpdateWidget(old);
    // A seat can change hands, and the frame with it. Without this the new
    // owner would keep wearing the previous one's clip.
    if (old.url != widget.url) {
      _controller?.dispose();
      _controller = null;
      _releaseSlot();
      _ready = false;
      _open();
    }
  }

  int _openGen = 0;

  Future<void> _open() async {
    final gen = ++_openGen;
    if (_active >= _maxActive) {
      debugPrint('🎞️ [ProductVideoLayer] cap of $_maxActive reached — ${widget.url} not played');
      return;
    }
    _active++;
    _holdsSlot = true;
    // Disk-cached copy first so a re-mounted frame/banner does not re-download.
    final url = widget.url;
    VideoPlayerController controller;
    try {
      final cached = await DefaultCacheManager().getSingleFile(url);
      controller = VideoPlayerController.file(File(cached.path));
    } catch (_) {
      controller = VideoPlayerController.networkUrl(Uri.parse(url));
    }
    if (!mounted || !_holdsSlot || url != widget.url || gen != _openGen) {
      // Unmounted (or released under memory pressure) while the file loaded.
      await controller.dispose();
      return;
    }
    _controller = controller;
    try {
      await controller.initialize();
      await controller.setVolume(0);
      await controller.setLooping(true);
      if (!mounted) return;
      setState(() => _ready = true);
      if (_onScreen) await controller.play();
    } catch (e) {
      // Decoration must never break the screen it decorates. Leave `_ready`
      // false so this renders as empty, exactly like a missing image — and
      // hand the decoder slot back, since a failed player plays nothing.
      debugPrint('🎞️ [ProductVideoLayer] ${widget.url} failed: $e');
      if (identical(_controller, controller)) {
        _controller = null;
        await controller.dispose();
        _releaseSlot();
      }
    }
  }

  @override
  void dispose() {
    MemoryGuard.pressure.removeListener(_onMemoryPressure);
    _controller?.dispose();
    _releaseSlot();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (!_ready || controller == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: RepaintBoundary(
        child: FittedBox(
          fit: widget.fit,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: controller.value.size.width,
            height: controller.value.size.height,
            child: VideoPlayer(controller),
          ),
        ),
      ),
    );
  }
}
