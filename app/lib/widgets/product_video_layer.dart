import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/device_tier.dart';
import '../services/memory_guard.dart';
import '../services/silent_video.dart';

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
  static int get activeCount => _Clip.live.length;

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

/// One decoder per clip, however many widgets wear it: five chat lines with
/// the same video bubble used to run five players on the same file.
class _Clip extends ChangeNotifier {
  _Clip(this.url);

  static final Map<String, _Clip> live = {};

  final String url;
  final Set<_ProductVideoLayerState> holders = {};
  VideoPlayerController? controller;
  bool ready = false;
  bool _closed = false;

  Future<void> open() async {
    try {
      final c = await decorController(url);
      if (_closed) {
        // Everyone left (or memory ran short) while the file loaded.
        await c.dispose();
        return;
      }
      controller = c;
      await c.initialize();
      await c.setVolume(0);
      await c.setLooping(true);
      if (_closed) return;
      ready = true;
      c.addListener(_stayPaused);
      sync();
      notifyListeners();
    } catch (e) {
      // Decoration must never break the screen it decorates. It renders as
      // empty, exactly like a missing image, and the decoder slot goes back.
      debugPrint('[ProductVideoLayer] $url failed: $e');
      if (!_closed) _close();
    }
  }

  bool get _seen => holders.any((h) => h._onScreen);

  /// Plays while at least one widget showing it can be seen.
  void sync() {
    final c = controller;
    if (c == null || !ready) return;
    if (_seen && !c.value.isPlaying) {
      c.play().catchError((Object e) => debugPrint('[ProductVideoLayer] $e'));
    } else if (!_seen && c.value.isPlaying) {
      c.pause();
    }
  }

  /// The plugin restarts what was playing when the app comes back, even if a
  /// page has covered it since.
  void _stayPaused() {
    if (!_seen && (controller?.value.isPlaying ?? false)) controller!.pause();
  }

  void release(_ProductVideoLayerState holder, {bool later = false}) {
    if (!holders.remove(holder)) return;
    removeListener(holder._onClip);
    holders.isEmpty ? _close(later: later) : sync();
  }

  void _close({bool later = false}) {
    _closed = true;
    ready = false;
    if (identical(live[url], this)) live.remove(url);
    final c = controller;
    controller = null;
    if (c == null) return;
    c.removeListener(_stayPaused);
    if (!later) {
      c.dispose();
      return;
    }
    // After the frame that drops the VideoPlayer, not under it (see the seat
    // effect release in RoomScreen).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 500), c.dispose);
    });
  }
}

class _ProductVideoLayerState extends State<ProductVideoLayer> {
  _Clip? _clip;

  /// The decoder is asked for once per clip, and only once the layer can be
  /// seen: the profile tab is built behind the home page at every start.
  bool _asked = false;

  /// False under a covering page or on a hidden tab: nobody can see the clip,
  /// so it stops decoding until it is back.
  bool _onScreen = false;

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

  @override
  void initState() {
    super.initState();
    MemoryGuard.pressure.addListener(_onMemoryPressure);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onScreen = TickerMode.of(context);
    if (_onScreen && !_asked) {
      _attach();
    } else {
      _clip?.sync();
    }
  }

  @override
  void didUpdateWidget(covariant ProductVideoLayer old) {
    super.didUpdateWidget(old);
    // A seat can change hands, and the frame with it. Without this the new
    // owner would keep wearing the previous one's clip.
    if (old.url != widget.url) {
      _detach();
      _asked = false;
      if (_onScreen) _attach();
    }
  }

  void _attach() {
    _asked = true;
    final url = widget.url;
    var clip = _Clip.live[url];
    final isNew = clip == null;
    if (isNew) {
      if (_Clip.live.length >= _maxActive) {
        debugPrint('[ProductVideoLayer] cap of $_maxActive reached, $url not played');
        return;
      }
      clip = _Clip.live[url] = _Clip(url);
    }
    _clip = clip;
    clip.holders.add(this);
    clip.addListener(_onClip);
    isNew ? clip.open() : clip.sync();
  }

  void _detach({bool later = false}) {
    _clip?.release(this, later: later);
    _clip = null;
  }

  void _onClip() {
    if (mounted) setState(() {});
  }

  /// The phone is short of memory: give the decoder back and show nothing,
  /// like a clip past the cap. It plays again when this layer is rebuilt for
  /// another clip or mounted anew.
  void _onMemoryPressure() {
    if (_clip == null) return;
    _detach(later: true);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    MemoryGuard.pressure.removeListener(_onMemoryPressure);
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clip = _clip;
    final controller = clip?.controller;
    if (controller == null || !clip!.ready) return const SizedBox.shrink();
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
