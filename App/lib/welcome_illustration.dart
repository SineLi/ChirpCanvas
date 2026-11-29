import 'package:flutter/material.dart';

import 'welcome_illustration_native.dart'
    if (dart.library.js_interop) 'welcome_illustration_web.dart';

class WelcomeIllustration extends StatefulWidget {
  const WelcomeIllustration({super.key});

  @override
  State<WelcomeIllustration> createState() => _WelcomeIllustrationState();
}

class _WelcomeIllustrationState extends State<WelcomeIllustration> {
  AssetBundle? _bundle;
  late Future<String> _svg;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bundle = DefaultAssetBundle.of(context);
    if (_bundle != bundle) {
      _bundle = bundle;
      _svg = bundle.loadString('assets/oobe/welcome.svg');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final background = colors.surfaceContainer;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final cacheKey = (
      colors.surfaceContainer,
      colors.surfaceContainerLowest,
      colors.primaryContainer,
      colors.secondaryContainer,
      colors.outlineVariant,
      colors.onSurface,
      reducedMotion,
    );
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: ColoredBox(
          color: background,
          child: FutureBuilder<String>(
            future: _svg,
            builder: (context, snapshot) {
              final svg = snapshot.data;
              if (svg == null) return const SizedBox.expand();
              return Semantics(
                image: true,
                excludeSemantics: true,
                label: '手机化作一扇窗，窗外小鸟落枝鸣唱',
                child: IgnorePointer(
                  child: WelcomeIllustrationView(
                    cacheKey: cacheKey,
                    document: _document(svg, colors, reducedMotion),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

String _cssColor(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

String _document(String svg, ColorScheme colors, bool reducedMotion) {
  final content = reducedMotion
      ? svg.replaceFirst(
          '@media (prefers-reduced-motion: reduce)',
          '@media all',
        )
      : svg;
  // Supply the theme only to the phone and frame's color tokens. The SVG's
  // outdoor shapes keep their own palette, independently of the app theme.
  return '''
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<style>
:root {
  color-scheme: only light;
  --m3-surface: ${_cssColor(colors.surfaceContainer)};
  --m3-surfaceContainerLowest: ${_cssColor(colors.surfaceContainerLowest)};
  --m3-primaryContainer: ${_cssColor(colors.primaryContainer)};
  --m3-secondaryContainer: ${_cssColor(colors.secondaryContainer)};
  --m3-outlineVariant: ${_cssColor(colors.outlineVariant)};
  --m3-onSurface: ${_cssColor(colors.onSurface)};
}
html, body { width: 100%; height: 100%; margin: 0; overflow: hidden; }
body { background: var(--m3-surface); }
svg { display: block; width: 100%; height: 100%; }
</style>
</head>
<body>
$content
</body>
</html>
''';
}
