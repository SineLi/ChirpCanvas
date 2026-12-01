import 'dart:async';

import 'package:flutter/material.dart';

import 'frame_controller.dart';
import 'frame_pairing.dart';

const pageAppBarExpandedHeight = 164.0;
const _pageMaxWidth = 840.0;

double _pageGutter(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 800 ? 32 : 16;

class PageContent extends StatelessWidget {
  const PageContent({
    super.key,
    required this.children,
    this.top = 12,
    this.bottom = 24,
  });

  final List<Widget> children;
  final double top;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final horizontal = _pageGutter(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _pageMaxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(horizontal, top, horizontal, bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// Applies the same column width and gutter as [PageContent] to lazy slivers.
class PageSliver extends StatelessWidget {
  const PageSliver({super.key, required this.sliver});

  final Widget sliver;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final extraWidth = (constraints.crossAxisExtent - _pageMaxWidth).clamp(
        0.0,
        double.infinity,
      );
      return SliverPadding(
        padding: EdgeInsets.symmetric(
          horizontal: _pageGutter(context) + extraWidth / 2,
        ),
        sliver: sliver,
      );
    },
  );
}

void showFeedback(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
}

/// 设置页和首次引导共用保存反馈。写入未确认时保留设备读回的值。
Future<bool> saveFrameChange(
  BuildContext context,
  FutureOr<void> Function() save,
) async {
  try {
    await save();
    return true;
  } on FrameWriteFailure catch (failure) {
    if (context.mounted) showFeedback(context, failure.message);
  } on FramePairingFailure catch (failure) {
    if (context.mounted) showFeedback(context, failure.message);
  }
  return false;
}
