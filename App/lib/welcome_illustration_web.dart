import 'dart:js_interop';

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

const bool oobeAnimationSupported = true;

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
  web.HTMLIFrameElement? _frame;
  bool _frameLoaded = false;

  @override
  void didUpdateWidget(covariant WelcomeIllustrationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.cacheKey != oldWidget.cacheKey) {
      _frame = null;
      _frameLoaded = false;
    } else if (widget.phase != oldWidget.phase && _frameLoaded) {
      _postPhase(widget.phase);
    }
  }

  void _postPhase(String phase) {
    _frame?.contentWindow?.postMessage(phase.toJS, '*'.toJS);
  }

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    key: ValueKey(widget.cacheKey),
    tagName: 'iframe',
    hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    onElementCreated: (element) {
      final frame = element as web.HTMLIFrameElement;
      _frame = frame;
      _frameLoaded = false;
      frame.onLoad.first.then((_) {
        if (!mounted || _frame != frame) return;
        _frameLoaded = true;
        _postPhase(widget.phase);
      });
      frame
        ..setAttribute('sandbox', 'allow-scripts')
        ..setAttribute('aria-hidden', 'true')
        ..tabIndex = -1
        ..setAttribute('srcdoc', widget.document);
      frame.style
        ..display = 'block'
        ..border = '0'
        ..width = '100%'
        ..height = '100%'
        ..pointerEvents = 'none';
    },
  );
}
