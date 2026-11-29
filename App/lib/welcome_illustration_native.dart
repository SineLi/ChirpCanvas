import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

class WelcomeIllustrationView extends StatefulWidget {
  const WelcomeIllustrationView({
    super.key,
    required this.cacheKey,
    required this.document,
  });

  final Object cacheKey;
  final String document;

  @override
  State<WelcomeIllustrationView> createState() =>
      _WelcomeIllustrationViewState();
}

class _WelcomeIllustrationViewState extends State<WelcomeIllustrationView> {
  late final WebViewController? _controller = WebViewPlatform.instance == null
      ? null
      : WebViewController();
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant WelcomeIllustrationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.cacheKey != oldWidget.cacheKey) unawaited(_load());
  }

  Future<void> _load() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      try {
        await controller.setBackgroundColor(const Color(0x00000000));
      } catch (_) {
        // Some WebView implementations do not support transparent backgrounds.
      }
      await controller.setJavaScriptMode(JavaScriptMode.disabled);
      if (!mounted) return;
      await controller.loadHtmlString(widget.document);
      if (mounted && _failed) setState(() => _failed = false);
    } catch (error) {
      debugPrint('Welcome illustration could not load: $error');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return controller == null || _failed
        ? const SizedBox.expand()
        : WebViewWidget(controller: controller);
  }
}
