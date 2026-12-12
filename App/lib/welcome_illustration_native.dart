import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

bool get oobeAnimationSupported => WebViewPlatform.instance != null;

class WelcomeIllustrationView extends StatefulWidget {
  const WelcomeIllustrationView({
    super.key,
    required this.cacheKey,
    required this.document,
    required this.phase,
  });

  final Object cacheKey;
  final String document;
  final String phase;

  @override
  State<WelcomeIllustrationView> createState() =>
      _WelcomeIllustrationViewState();
}

class _WelcomeIllustrationViewState extends State<WelcomeIllustrationView> {
  late final WebViewController? _controller = WebViewPlatform.instance == null
      ? null
      : WebViewController();
  bool _configured = false;
  bool _failed = false;
  bool _loaded = false;
  bool _pageFinished = false;
  String? _loadedInitialPhase;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_initAndLoad());
  }

  @override
  void didUpdateWidget(covariant WelcomeIllustrationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_loadGeneration == 0) return;
    if (widget.cacheKey != oldWidget.cacheKey) {
      unawaited(_load());
    } else if (widget.phase != oldWidget.phase && (_loaded || _pageFinished)) {
      unawaited(_setPhase(widget.phase));
    }
  }

  Future<void> _initAndLoad() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      try {
        await controller.setBackgroundColor(const Color(0x00000000));
      } catch (_) {
        // Some WebView implementations do not support transparent backgrounds.
      }
      // Must finish before mounting WebViewWidget: webview_flutter_ohos reads
      // javaScriptAccess (default false) and backgroundColor once in build().
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      try {
        await controller.setNavigationDelegate(
          NavigationDelegate(onPageFinished: _handlePageFinished),
        );
      } catch (_) {
        // Fallback if the active WebView platform lacks navigation delegates.
      }
      if (!mounted) return;
      setState(() => _configured = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _loadGeneration == 0) {
          unawaited(_load());
        }
      });
    } catch (error) {
      debugPrint('OOBE illustration could not initialize: $error');
      if (mounted) setState(() => _failed = true);
    }
  }

  void _handlePageFinished(String _) {
    if (!mounted || _loadGeneration == 0) return;
    _pageFinished = true;
    // On OHOS loadHtmlString resolves before ArkWeb finishes parsing scripts;
    // re-apply the current phase once onPageEnd fires.
    unawaited(_setPhase(widget.phase));
  }

  Future<void> _setPhase(String phase) async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.runJavaScript(
        "window.__oobeSetPhase && window.__oobeSetPhase('$phase');",
      );
    } catch (_) {
      // Ignore transient JS errors if the page is tearing down.
    }
  }

  Future<void> _load() async {
    final controller = _controller;
    if (controller == null) return;
    final generation = ++_loadGeneration;
    final initialPhase = widget.phase;
    _loaded = false;
    _pageFinished = false;
    _loadedInitialPhase = initialPhase;
    try {
      await controller.loadHtmlString(widget.document);
      if (!mounted || generation != _loadGeneration) return;
      _loaded = true;
      if (_failed) setState(() => _failed = false);
      if (widget.phase != _loadedInitialPhase) {
        await _setPhase(widget.phase);
      }
    } catch (error) {
      debugPrint('OOBE illustration could not load: $error');
      if (mounted && generation == _loadGeneration) {
        setState(() => _failed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return controller == null || !_configured || _failed
        ? const SizedBox.expand()
        : WebViewWidget(controller: controller);
  }
}
