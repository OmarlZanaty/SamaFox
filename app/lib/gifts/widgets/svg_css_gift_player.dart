import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../models/gift.dart';
import '../../widgets/app_network_image.dart';
import '../../services/crash_reporter.dart';

/// Renders an SVG_CSS gift via a transparent WebView.
/// Hard rules per spec:
///  - JavaScript disabled
///  - Transparent background
///  - Pointer events ignored
///  - Forced completion timer with 500ms grace
class SvgCssGiftPlayer extends StatefulWidget {
  const SvgCssGiftPlayer({
    super.key,
    required this.gift,
    required this.onComplete,
    this.onError,
  });

  final Gift gift;
  final VoidCallback onComplete;
  final VoidCallback? onError;

  @override
  State<SvgCssGiftPlayer> createState() => _SvgCssGiftPlayerState();
}

class _SvgCssGiftPlayerState extends State<SvgCssGiftPlayer> {
  /// Null for a picture gift: no native WebView is built just to show an icon
  /// (it used to be, once per flight, and a phone whose WebView failed to start
  /// then drew nothing at all).
  WebViewController? _controller;
  Timer? _hardTimer;
  Timer? _loadFallback;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    final html = widget.gift.animationHtml;
    if (html == null || html.isEmpty) {
      // Schedule completion next frame to avoid setState during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onError?.call();
        _markComplete();
      });
    } else {
      try {
        final controller = WebViewController();
        _controller = controller;
        // These fail asynchronously on a phone whose WebView is broken: the
        // try below only sees a synchronous failure.
        unawaited(Future.wait([
          controller.setJavaScriptMode(JavaScriptMode.disabled),
          controller.setBackgroundColor(const Color(0x00000000)),
          controller.loadHtmlString(html, baseUrl: 'about:blank'),
        ]).then((_) {}, onError: (Object e) => _webViewFailed(controller, e)));
      } catch (e) {
        // Still in initState: no setState, the first build shows the icon.
        _controller = null;
        _reportWebViewFailure(e);
      }
      _loadFallback = Timer(const Duration(milliseconds: 500), () {
        // visible content should be present by now; if not we still proceed.
      });
    }

    _hardTimer = Timer(
      Duration(milliseconds: widget.gift.animationMs + 500),
      _markComplete,
    );
  }

  /// No usable WebView on this phone: the gift's icon stands in.
  void _webViewFailed(WebViewController controller, Object e) {
    _reportWebViewFailure(e);
    if (!mounted || !identical(_controller, controller)) return;
    setState(() => _controller = null);
  }

  void _reportWebViewFailure(Object e) => CrashReporter.event(
      'fx', 'svg gift webview failed: gift=${widget.gift.id} $e', level: 'warn');

  void _markComplete() {
    if (_completed) return;
    _completed = true;
    widget.onComplete();
  }

  @override
  void dispose() {
    _hardTimer?.cancel();
    _loadFallback?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final html = widget.gift.animationHtml;
    final controller = _controller;
    if (html == null || html.isEmpty || controller == null) {
      return Center(
        child: AppNetworkImage(
          widget.gift.iconUrl,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      );
    }
    return IgnorePointer(
      ignoring: true,
      child: WebViewWidget(controller: controller),
    );
  }
}
