import 'package:flutter/material.dart';

import 'welcome_illustration_native.dart'
    if (dart.library.js_interop) 'welcome_illustration_web.dart';

enum OobeAnimationPhase {
  welcome,
  pairing,
  pairingSuccess,
  location,
  locationOutro,
}

class WelcomeIllustration extends StatelessWidget {
  const WelcomeIllustration({super.key});

  @override
  Widget build(BuildContext context) =>
      const OobeIllustration(phase: OobeAnimationPhase.welcome);
}

class OobeIllustration extends StatefulWidget {
  const OobeIllustration({super.key, required this.phase});

  static bool get supportsLiveAnimation => oobeAnimationSupported;

  final OobeAnimationPhase phase;

  @override
  State<OobeIllustration> createState() => _OobeIllustrationState();
}

class _OobeIllustrationState extends State<OobeIllustration> {
  AssetBundle? _bundle;
  late Future<({String welcomeSvg, String motionScript})> _assetsFuture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bundle = DefaultAssetBundle.of(context);
    if (_bundle != bundle) {
      _bundle = bundle;
      _assetsFuture = _loadAssets(bundle);
    }
  }

  Future<({String welcomeSvg, String motionScript})> _loadAssets(
    AssetBundle bundle,
  ) async {
    final results = await Future.wait([
      bundle.loadString('assets/oobe/welcome.svg'),
      bundle.loadString('assets/oobe/oobe_motion.js'),
    ]);
    return (welcomeSvg: results[0], motionScript: results[1]);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final background = colors.surfaceContainer;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final isDark = colors.brightness == Brightness.dark;
    // Intentionally exclude widget.phase so the underlying WebView/iframe stays
    // mounted for the entire OOBE flow and transitions seamlessly in place.
    final cacheKey = (
      colors.surfaceContainer,
      colors.surfaceContainerLowest,
      colors.primaryContainer,
      colors.secondaryContainer,
      colors.primary,
      colors.tertiary,
      colors.tertiaryContainer,
      colors.outlineVariant,
      colors.onSurface,
      isDark,
      reducedMotion,
    );
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.30).clamp(
      140.0,
      256.0,
    );
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: ColoredBox(
              color: background,
              child: FutureBuilder<({String welcomeSvg, String motionScript})>(
                future: _assetsFuture,
                builder: (context, snapshot) {
                  final assets = snapshot.data;
                  if (assets == null) return const SizedBox.expand();
                  return Semantics(
                    image: true,
                    excludeSemantics: true,
                    label: _semanticsLabel(widget.phase),
                    child: IgnorePointer(
                      child: WelcomeIllustrationView(
                        cacheKey: cacheKey,
                        phase: widget.phase.name,
                        document: _oobeStageDocument(
                          assets.welcomeSvg,
                          assets.motionScript,
                          colors,
                          reducedMotion,
                          widget.phase,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _semanticsLabel(OobeAnimationPhase phase) => switch (phase) {
  OobeAnimationPhase.welcome => '手机化作一扇窗，窗外小鸟落枝鸣唱',
  OobeAnimationPhase.pairing => '手机与相框通过蓝牙配对连接',
  OobeAnimationPhase.pairingSuccess => '相框与手机蓝牙配对成功',
  OobeAnimationPhase.location => '相框融入地球定位并展示日夜轮转',
  OobeAnimationPhase.locationOutro => '完成设置并弹出相框庆祝动画',
};

String _cssColor(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';

String _themeVariablesCss(ColorScheme colors) {
  final isDark = colors.brightness == Brightness.dark;
  final success = isDark ? '#7AD79B' : '#2E7D52';
  final successContainer = isDark ? '#1B4B2F' : '#D4F0DE';
  return '''
:root {
  color-scheme: only light;
  --m3-surface: ${_cssColor(colors.surfaceContainer)};
  --m3-surfaceContainerLowest: ${_cssColor(colors.surfaceContainerLowest)};
  --m3-primaryContainer: ${_cssColor(colors.primaryContainer)};
  --m3-secondaryContainer: ${_cssColor(colors.secondaryContainer)};
  --m3-primary: ${_cssColor(colors.primary)};
  --m3-tertiary: ${_cssColor(colors.tertiary)};
  --m3-tertiaryContainer: ${_cssColor(colors.tertiaryContainer)};
  --m3-outlineVariant: ${_cssColor(colors.outlineVariant)};
  --m3-onSurface: ${_cssColor(colors.onSurface)};
  --m3-success: $success;
  --m3-successContainer: $successContainer;
}''';
}

String _oobeStageDocument(
  String welcomeSvg,
  String motionScript,
  ColorScheme colors,
  bool reducedMotion,
  OobeAnimationPhase initialPhase,
) {
  final preparedSvg =
      (reducedMotion
              ? welcomeSvg.replaceFirst(
                  '@media (prefers-reduced-motion: reduce)',
                  '@media all',
                )
              : welcomeSvg)
          .replaceAll('</script', '<\\/script');
  final safeScript = motionScript.replaceAll('</script', '<\\/script');
  return '''
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<style>
${_themeVariablesCss(colors)}
html, body { width: 100%; height: 100%; margin: 0; overflow: hidden; }
body { background: var(--m3-surface); }
#stage { position: relative; width: 100%; height: 100%; overflow: hidden; }
#welcome-wrap { position: absolute; inset: 0; }
#welcome-wrap > svg, #stage > svg { display: block; width: 100%; height: 100%; }
</style>
</head>
<body>
<div id="stage">
  <div id="welcome-wrap">$preparedSvg</div>
</div>
<script>
$safeScript
</script>
<script>
(function () {
  var motion = window.ChirpOobeMotion;
  if (!motion) return;

  var S1_END = 10 / 1.5;
  var S2_LOOP_START = S1_END + motion.SEGMENT_2_LOOP_START;
  var S2_LOOP_END = S1_END + motion.SEGMENT_2_LOOP_END;
  var S2_END = S1_END + motion.SEGMENT_2_DURATION;
  var S3_LOOP_START = S2_END + motion.SEGMENT_3_LOOP_START;
  var S3_LOOP_END = S2_END + motion.SEGMENT_3_LOOP_END;
  var S3_DAY_OUTRO_END = S2_END + motion.SEGMENT_3_DURATION;
  // Strictly < SEGMENT_3_NIGHT_OUTRO_START so Day outro settles without tripping Night outro's entry frame.
  var S3_DAY_OUTRO_SETTLE = S3_DAY_OUTRO_END - 1e-3;
  var S3_NIGHT_OUTRO_START = S2_END + motion.SEGMENT_3_NIGHT_OUTRO_START;
  var S3_NIGHT_OUTRO_END = S2_END + motion.SEGMENT_3_NIGHT_OUTRO_END;
  var PAIRING_PERIOD = motion.PAIRING_LOOP_PERIOD;
  var DAYNIGHT_PERIOD = motion.DAY_NIGHT_LOOP_PERIOD;
  var DAY_HOLD_END_GLOBAL = S3_LOOP_START + DAYNIGHT_PERIOD * 0.3;
  var NIGHT_WIN = motion.NIGHT_OUTRO_ENTRY_LOOP_WINDOW || [
    DAYNIGHT_PERIOD * 0.5,
    DAYNIGHT_PERIOD * 0.8,
  ];
  var NIGHT_ENTRY_GLOBAL = S3_LOOP_START + NIGHT_WIN[0];
  var NIGHT_EXIT_GLOBAL = S3_LOOP_START + NIGHT_WIN[1];

  var stage = document.getElementById('stage');
  var welcomeWrap = document.getElementById('welcome-wrap');
  var welcomeSvg = welcomeWrap ? welcomeWrap.querySelector('svg') : null;
  var innerRect = welcomeSvg ? welcomeSvg.querySelector('.cc-inner') : null;
  var edgeRect = welcomeSvg ? welcomeSvg.querySelector('.cc-edge') : null;

  var pairing = motion.createPairingSegment();
  pairing.element.style.position = 'absolute';
  pairing.element.style.inset = '0';
  pairing.element.style.display = 'none';

  var locationSeg = motion.createLocationSegment();
  locationSeg.element.style.position = 'absolute';
  locationSeg.element.style.inset = '0';
  locationSeg.element.style.display = 'none';

  stage.appendChild(pairing.element);
  stage.appendChild(locationSeg.element);

  var CLIP_PROPS = ['x', 'y', 'width', 'height', 'rx'];
  function syncClipRectFromEdge() {
    if (!innerRect || !edgeRect) return;
    var edgeStyle = getComputedStyle(edgeRect);
    var innerStyle = getComputedStyle(innerRect);
    if (innerStyle.width === edgeStyle.width) return;
    for (var i = 0; i < CLIP_PROPS.length; i += 1) {
      var prop = CLIP_PROPS[i];
      var value = edgeStyle.getPropertyValue(prop);
      if (!value) continue;
      innerRect.style.setProperty(prop, value);
      innerRect.setAttribute(prop, value.replace(/px\$/, ''));
    }
  }

  function scrubSvgAnimations(timeMs) {
    if (!welcomeSvg || typeof welcomeSvg.getAnimations !== 'function') return;
    var anims = welcomeSvg.getAnimations({ subtree: true });
    for (var i = 0; i < anims.length; i += 1) {
      var anim = anims[i];
      if (anim.playState !== 'paused') anim.pause();
      anim.currentTime = timeMs;
    }
  }

  var reduced = ${reducedMotion ? 'true' : 'false'};
  var target = '${initialPhase.name}';

  if (welcomeSvg && !reduced) {
    welcomeSvg.getBoundingClientRect();
    scrubSvgAnimations(0);
  }
  pairing.update(0);
  locationSeg.update(0);

  function initialTimeFor(phase) {
    if (phase === 'pairing') return S1_END;
    if (phase === 'pairingSuccess') return S2_LOOP_END;
    if (phase === 'location') return S2_END;
    if (phase === 'locationOutro') return S3_LOOP_END;
    return 0;
  }

  function reducedTimeFor(phase) {
    if (phase === 'pairing') return S2_LOOP_START;
    if (phase === 'pairingSuccess') return S2_END;
    if (phase === 'location') return S3_LOOP_START;
    if (phase === 'locationOutro') return S3_NIGHT_OUTRO_END;
    return 0;
  }

  function renderAt(timeSec) {
    if (timeSec < S1_END) {
      if (welcomeWrap) welcomeWrap.style.display = 'block';
      pairing.element.style.display = 'none';
      locationSeg.element.style.display = 'none';
      if (!reduced && welcomeSvg) {
        scrubSvgAnimations(timeSec * 1000);
        welcomeSvg.getBoundingClientRect();
        syncClipRectFromEdge();
      }
    } else if (timeSec < S2_END) {
      if (welcomeWrap) welcomeWrap.style.display = 'none';
      pairing.element.style.display = 'block';
      locationSeg.element.style.display = 'none';
      pairing.update(timeSec - S1_END);
    } else {
      if (welcomeWrap) welcomeWrap.style.display = 'none';
      pairing.element.style.display = 'none';
      locationSeg.element.style.display = 'block';
      locationSeg.update(Math.min(motion.SEGMENT_3_EXTENDED_DURATION, timeSec - S2_END));
    }
  }

  var t = reduced ? reducedTimeFor(target) : initialTimeFor(target);
  renderAt(t);

  if (reduced) {
    window.__oobeSetPhase = function (nextPhase) {
      if (!nextPhase) return;
      target = nextPhase;
      renderAt(reducedTimeFor(target));
    };
  } else {
    var rafId = 0;
    var lastTs = null;
    var outroMode = target === 'locationOutro' ? 'day' : null;

    function isSettled() {
      if (target === 'pairingSuccess') return t >= S2_END;
      if (target === 'locationOutro') {
        if (outroMode === 'night') return t >= S3_NIGHT_OUTRO_END;
        if (outroMode === 'day') return t >= S3_DAY_OUTRO_SETTLE;
      }
      return false;
    }

    function step(ts) {
      if (lastTs === null) {
        lastTs = ts;
        rafId = requestAnimationFrame(step);
        return;
      }
      var dt = Math.min(0.05, Math.max(0, (ts - lastTs) / 1000));
      lastTs = ts;

      if (target === 'welcome') {
        t = (t + dt) % S1_END;
      } else if (target === 'pairing') {
        if (t < S1_END) {
          var speed1 = (S1_END - t) > 0.6 ? 2.2 : 1.0;
          t = Math.min(S1_END, t + dt * speed1);
        } else if (t < S2_LOOP_START) {
          t = Math.min(S2_LOOP_START, t + dt);
        } else {
          t = S2_LOOP_START + (((t - S2_LOOP_START) + dt) % PAIRING_PERIOD);
        }
      } else if (target === 'pairingSuccess') {
        if (t < S1_END) {
          t = Math.min(S1_END, t + dt * 3.0);
        } else if (t < S2_LOOP_START) {
          t += dt * 2.5;
          if (t >= S2_LOOP_START) t = S2_LOOP_END;
        } else if (t < S2_LOOP_END) {
          t = Math.min(S2_LOOP_END, t + dt * 1.8);
        } else if (t < S2_END) {
          t = Math.min(S2_END, t + dt);
        }
      } else if (target === 'location') {
        if (t < S1_END) {
          t = Math.min(S1_END, t + dt * 3.0);
        } else if (t < S2_LOOP_START) {
          t += dt * 2.5;
          if (t >= S2_LOOP_START) t = S2_LOOP_END;
        } else if (t < S2_LOOP_END) {
          t = Math.min(S2_LOOP_END, t + dt * 1.8);
        } else if (t < S2_END) {
          t = Math.min(S2_END, t + dt);
        } else if (t < S3_LOOP_START) {
          t = Math.min(S3_LOOP_START, t + dt);
        } else {
          t = S3_LOOP_START + (((t - S3_LOOP_START) + dt) % DAYNIGHT_PERIOD);
        }
      } else if (target === 'locationOutro') {
        if (t < S1_END) {
          t = Math.min(S1_END, t + dt * 3.0);
        } else if (t < S2_LOOP_START) {
          t += dt * 2.5;
          if (t >= S2_LOOP_START) t = S2_LOOP_END;
        } else if (t < S2_LOOP_END) {
          t = Math.min(S2_LOOP_END, t + dt * 1.8);
        } else if (t < S2_END) {
          t = Math.min(S2_END, t + dt);
        } else if (t < S3_LOOP_START) {
          t += dt * 2.5;
          if (t >= S3_LOOP_START) {
            outroMode = 'day';
            t = S3_LOOP_END;
          }
        } else if (outroMode === 'night') {
          if (t < NIGHT_ENTRY_GLOBAL) {
            t += dt * 1.4;
            if (t >= NIGHT_ENTRY_GLOBAL) t = S3_NIGHT_OUTRO_START;
          } else if (t < S3_NIGHT_OUTRO_START) {
            t = S3_NIGHT_OUTRO_START;
          } else if (t < S3_NIGHT_OUTRO_END) {
            t = Math.min(S3_NIGHT_OUTRO_END, t + dt);
          }
        } else {
          outroMode = 'day';
          if (t < S3_LOOP_END) {
            t = Math.min(S3_LOOP_END, t + dt * 1.4);
          } else if (t < S3_DAY_OUTRO_SETTLE) {
            t = Math.min(S3_DAY_OUTRO_SETTLE, t + dt);
          }
        }
      }

      renderAt(t);
      if (isSettled()) {
        rafId = 0;
        lastTs = null;
      } else {
        rafId = requestAnimationFrame(step);
      }
    }

    window.__oobeSetPhase = function (nextPhase) {
      if (!nextPhase || nextPhase === target) return;
      target = nextPhase;
      if (nextPhase !== 'locationOutro') {
        outroMode = null;
      } else if (t >= S3_LOOP_START && t < S3_LOOP_END) {
        if (t <= DAY_HOLD_END_GLOBAL) {
          // Steady Day hold [0..1.2s]: enter Day outro immediately (identical pose).
          outroMode = 'day';
          t = S3_LOOP_END;
        } else if (t < NIGHT_ENTRY_GLOBAL) {
          // Mid-flip Day -> Night (1.2..2.0s): finish flip into Night, then Night outro.
          outroMode = 'night';
        } else if (t <= NIGHT_EXIT_GLOBAL) {
          // Steady Night hold [2.0..3.2s]: enter Night outro immediately (identical pose).
          outroMode = 'night';
          t = S3_NIGHT_OUTRO_START;
        } else {
          // Mid-flip Night -> Day (3.2..4.0s): finish flip into Day, then Day outro.
          outroMode = 'day';
        }
      } else if (t < S3_LOOP_START) {
        outroMode = 'day';
      }
      if (!isSettled() && !rafId) {
        lastTs = null;
        rafId = requestAnimationFrame(step);
      }
    };

    if (!isSettled()) {
      rafId = requestAnimationFrame(step);
    }
  }

  window.addEventListener('message', function (event) {
    if (typeof event.data === 'string' && window.__oobeSetPhase) {
      window.__oobeSetPhase(event.data);
    }
  });
})();
</script>
</body>
</html>
''';
}
