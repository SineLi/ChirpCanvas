import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'bird_catalog.dart';
import 'frame_dates.dart';
import 'detection.dart';
import 'network_access.dart';
import 'ohos_capabilities.dart';

class DetectionList extends StatelessWidget {
  const DetectionList({
    super.key,
    required this.entries,
    required this.log,
    this.isSpeciesList = false,
    this.newEvents = const {},
  });

  final List<Detection> entries;
  final DetectionLog log;
  final bool isSpeciesList;
  final Set<Detection> newEvents;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nameStyle = theme.textTheme.titleMedium?.copyWith(
      fontSize: 18,
      fontWeight: FontWeight.w600,
    );
    final scientificNameStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return SliverPadding(
      padding: const EdgeInsets.all(4),
      sliver: SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          final isFirst = index == 0;
          final isLast = index == entries.length - 1;
          const radius = 12.0;
          final borderRadius = BorderRadius.vertical(
            top: isFirst ? const Radius.circular(radius) : Radius.zero,
            bottom: isLast ? const Radius.circular(radius) : Radius.zero,
          );
          return CustomPaint(
            foregroundPainter: _CardItemBorderPainter(
              isFirst: isFirst,
              isLast: isLast,
              radius: radius,
              color: theme.colorScheme.outlineVariant,
            ),
            child: ClipRRect(
              borderRadius: borderRadius,
              child: Material(
                color: theme.colorScheme.surface,
                child: ListTile(
                  leading: Badge(
                    backgroundColor: entry.bird.markerColorFor(
                      theme.brightness,
                    ),
                    smallSize: 9,
                    alignment: Alignment.bottomRight,
                    offset: const Offset(-2, -8),
                    child: _BirdAvatar(bird: entry.bird),
                  ),
                  title: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(entry.bird.label, style: nameStyle),
                      if (newEvents.contains(entry))
                        Badge(
                          backgroundColor: theme.colorScheme.tertiaryContainer,
                          textColor: theme.colorScheme.onTertiaryContainer,
                          label: const Text('New', semanticsLabel: '今日首次发现'),
                        ),
                    ],
                  ),
                  subtitle: Text(
                    entry.previousGeneration
                        ? '${entry.bird.scientificName} · 旧日志世代'
                        : entry.bird.scientificName,
                    style: scientificNameStyle,
                  ),
                  trailing: isSpeciesList
                      ? null
                      : Text(
                          entry.timeValid ? formatTime(entry.time) : '时间未确认',
                        ),
                  onTap: () => _showDetection(context, entry),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showDetection(BuildContext context, Detection entry) {
    // Create the network image in the sheet so browsing the list stays local.
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      scrollControlDisabledMaxHeightRatio: 0.9,
      builder: (context) {
        final theme = Theme.of(context);
        final showPhotos =
            AppNetworkAccess.of(context).allowed &&
            entry.bird.photos.isNotEmpty;
        final metadata = [
          if (entry.logGeneration case final generation?
              when entry.previousGeneration)
            '旧日志世代 $generation',
        ];
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(entry.bird.label, style: theme.textTheme.headlineSmall),
                Text(
                  entry.bird.scientificName,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                if (showPhotos)
                  _BirdPhotoGallery(bird: entry.bird)
                else
                  _LocalBirdIllustration(bird: entry.bird),
                const SizedBox(height: 8),
                const Divider(height: 1),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${isSpeciesList ? '首次发现 · ' : ''}'
                        '${entry.timeValid ? _recordTimestamp(entry.time) : '时间未确认'}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        heightFactor: 1,
                        child: TextButton.icon(
                          onPressed: () =>
                              _openEncyclopedia(context, entry.bird),
                          icon: const Icon(Icons.open_in_new, size: 16),
                          label: const Text('查看鸟种百科'),
                        ),
                      ),
                    ),
                  ],
                ),
                if (metadata.isNotEmpty)
                  Text(
                    metadata.join(' · '),
                    style: theme.textTheme.labelMedium,
                  ),
                const SizedBox(height: 4),
                _RecentBirdDistribution(bird: entry.bird, log: log),
              ],
            ),
          ),
        );
      },
    );
  }
}

String _recordTimestamp(DateTime time) =>
    '${time.year}年${formatDate(time)} · ${formatTime(time)}';

Future<void> _openEncyclopedia(BuildContext context, BirdSpecies bird) async {
  final uri = bird.encyclopediaUri;
  try {
    if (isOhos) {
      await ohosCapabilities.invokeMethod<void>('openBrowser', {
        'url': uri.toString(),
      });
      return;
    }
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } on PlatformException {
    // The system could not launch the URL.
  } on MissingPluginException {
    // Some targets have no launcher implementation.
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('鸟种百科链接'),
      content: SelectableText(uri.toString()),
      actions: [
        TextButton(
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: uri.toString()));
            } on PlatformException {
              return;
            } on MissingPluginException {
              return;
            }
            if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
              Navigator.pop(context);
            }
          },
          child: const Text('复制链接'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

class _RecentBirdDistribution extends StatelessWidget {
  const _RecentBirdDistribution({required this.bird, required this.log});

  final BirdSpecies bird;
  final DetectionLog log;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = localToday;
    final counts = {
      for (var offset = -6; offset <= 0; offset++)
        DateUtils.addDaysToDate(today, offset): 0,
    };
    for (final entry in log.forSpecies(bird)) {
      if (!entry.timeValid) continue;
      final day = DateUtils.dateOnly(entry.time);
      if (counts[day] case final count?) counts[day] = count + 1;
    }
    final peak = counts.values.fold(
      1,
      (max, count) => count > max ? count : max,
    );
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('近 7 天识别分布', style: theme.textTheme.titleMedium),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final entry in counts.entries)
                  Expanded(
                    child: Semantics(
                      label: '${formatDate(entry.key)}，识别 ${entry.value} 次',
                      container: true,
                      excludeSemantics: true,
                      child: Column(
                        children: [
                          Text(
                            '${entry.value}',
                            style: theme.textTheme.labelMedium,
                          ),
                          const SizedBox(height: 4),
                          SizedBox(
                            width: 12,
                            height: 52.0 * entry.value / peak,
                            child: ColoredBox(
                              color: bird.markerColorFor(theme.brightness),
                            ),
                          ),
                          const Divider(height: 1),
                          const SizedBox(height: 4),
                          Text(
                            '${entry.key.day}日',
                            style: theme.textTheme.labelSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BirdPhotoGallery extends StatefulWidget {
  const _BirdPhotoGallery({required this.bird});

  final BirdSpecies bird;

  @override
  State<_BirdPhotoGallery> createState() => _BirdPhotoGalleryState();
}

class _BirdPhotoGalleryState extends State<_BirdPhotoGallery> {
  final _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _move(int page) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(page);
    } else {
      _controller.animateToPage(
        page,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final photos = widget.bird.photos;
    if (photos.isEmpty) return _LocalBirdIllustration(bird: widget.bird);
    final photo = photos[_page];
    final theme = Theme.of(context);
    final previewHeight = (MediaQuery.sizeOf(context).height * 0.24).clamp(
      136.0,
      216.0,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card.filled(
          margin: EdgeInsets.zero,
          color: widget.bird.tint,
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: previewHeight,
            child: PageView.builder(
              controller: _controller,
              itemCount: photos.length,
              onPageChanged: (page) => setState(() => _page = page),
              itemBuilder: (context, index) =>
                  _BirdPhotoImage(photo: photos[index]),
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () => _showPhotoCredit(context, photo),
                style: TextButton.styleFrom(
                  alignment: AlignmentDirectional.centerStart,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  foregroundColor: theme.colorScheme.onSurfaceVariant,
                ),
                child: Text(
                  'iNaturalist · ${photo.author}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
              ),
            ),
            if (photos.length > 1) ...[
              IconButton(
                tooltip: '上一张照片',
                onPressed: _page > 0 ? () => _move(_page - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                '${_page + 1} / ${photos.length}',
                style: theme.textTheme.labelSmall,
              ),
              IconButton(
                tooltip: '下一张照片',
                onPressed: _page + 1 < photos.length
                    ? () => _move(_page + 1)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ],
        ),
      ],
    );
  }

  void _showPhotoCredit(BuildContext context, BirdPhoto photo) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('照片来源与授权'),
        scrollable: true,
        content: SelectableText(
          '摄影者 ${photo.author}\n\n'
          '照片来源 iNaturalist\n${photo.source}\n\n'
          '许可 ${photo.license}\n${photo.licenseUrl}\n\n'
          '详情使用平台的大尺寸照片。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

class _LocalBirdIllustration extends StatelessWidget {
  const _LocalBirdIllustration({required this.bird});

  final BirdSpecies bird;

  @override
  Widget build(BuildContext context) {
    final portrait = bird.portrait;
    const placeholder = Center(
      child: Icon(Icons.flutter_dash_rounded, size: 36),
    );
    return Card.filled(
      margin: EdgeInsets.zero,
      child: SizedBox(
        height: 120,
        child: portrait == null
            ? placeholder
            : Image.asset(
                portrait.asset,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => placeholder,
                excludeFromSemantics: true,
              ),
      ),
    );
  }
}

class _BirdAvatar extends StatelessWidget {
  const _BirdAvatar({required this.bird});

  final BirdSpecies bird;

  @override
  Widget build(BuildContext context) {
    const diameter = 40.0;
    final portrait = bird.portrait;
    if (portrait == null) {
      return CircleAvatar(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: const Icon(Icons.flutter_dash_rounded, size: 22),
      );
    }
    final width = diameter * portrait.widthScale;
    final height = width / portrait.aspectRatio;
    return CircleAvatar(
      backgroundColor:
          bird.tint ?? Theme.of(context).colorScheme.surfaceContainerHigh,
      child: ClipOval(
        child: SizedBox.square(
          dimension: diameter,
          child: Stack(
            children: [
              Positioned(
                // Move the normalized head anchor to the center of the clip.
                left: diameter / 2 - width * portrait.headCenter.dx,
                top: diameter / 2 - height * portrait.headCenter.dy,
                width: width,
                height: height,
                child: Image.asset(
                  portrait.asset,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.none,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.flutter_dash_rounded, size: 22),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BirdPhotoImage extends StatelessWidget {
  const _BirdPhotoImage({required this.photo});

  final BirdPhoto photo;

  @override
  Widget build(BuildContext context) {
    final unavailable = Center(
      child: Icon(
        Icons.photo_outlined,
        size: 36,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        semanticLabel: '照片暂不可用',
      ),
    );
    return Image.network(
      photo.url,
      fit: BoxFit.contain,
      frameBuilder: (_, child, frame, synchronous) =>
          synchronous || frame != null
          ? child
          : const Center(
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: '正在加载照片',
                ),
              ),
            ),
      errorBuilder: (_, _, _) => unavailable,
    );
  }
}

class _CardItemBorderPainter extends CustomPainter {
  const _CardItemBorderPainter({
    required this.isFirst,
    required this.isLast,
    required this.radius,
    required this.color,
  });

  final bool isFirst;
  final bool isLast;
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    final arcRadius = Radius.circular(math.max(0.0, r - 0.5));
    if (isFirst && isLast) {
      final rect = (Offset.zero & size).deflate(0.5);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, arcRadius), paint);
      return;
    }
    final left = 0.5;
    final right = size.width - 0.5;
    final top = 0.5;
    final bottom = size.height - 0.5;
    final path = Path();
    if (isFirst) {
      path
        ..moveTo(left, size.height)
        ..lineTo(left, r)
        ..arcToPoint(Offset(r, top), radius: arcRadius)
        ..lineTo(size.width - r, top)
        ..arcToPoint(Offset(right, r), radius: arcRadius)
        ..lineTo(right, size.height);
    } else if (isLast) {
      path
        ..moveTo(left, 0)
        ..lineTo(left, size.height - r)
        ..arcToPoint(Offset(r, bottom), radius: arcRadius, clockwise: false)
        ..lineTo(size.width - r, bottom)
        ..arcToPoint(
          Offset(right, size.height - r),
          radius: arcRadius,
          clockwise: false,
        )
        ..lineTo(right, 0);
    } else {
      path
        ..moveTo(left, 0)
        ..lineTo(left, size.height)
        ..moveTo(right, 0)
        ..lineTo(right, size.height);
    }
    if (!isLast) {
      path
        ..moveTo(left, bottom)
        ..lineTo(right, bottom);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_CardItemBorderPainter old) =>
      isFirst != old.isFirst ||
      isLast != old.isLast ||
      radius != old.radius ||
      color != old.color;
}
