import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

class WelcomeIllustrationView extends StatelessWidget {
  const WelcomeIllustrationView({
    super.key,
    required this.cacheKey,
    required this.document,
  });

  final Object cacheKey;
  final String document;

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    key: ValueKey(cacheKey),
    tagName: 'iframe',
    hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    onElementCreated: (element) {
      final frame = element as web.HTMLIFrameElement;
      frame
        ..setAttribute('sandbox', '')
        ..setAttribute('aria-hidden', 'true')
        ..tabIndex = -1
        ..setAttribute('srcdoc', document);
      frame.style
        ..display = 'block'
        ..border = '0'
        ..width = '100%'
        ..height = '100%'
        ..pointerEvents = 'none';
    },
  );
}
