import 'dart:math' as math;

import 'hit_log_protocol.dart';
import 'hit_log_store.dart';

typedef HitLogPageCommitted = Future<void> Function(BigInt generation);

class HitLogSessionEnded implements Exception {
  const HitLogSessionEnded();
}

/// 一个相框会话的同步状态。优先让首页拿到新数据，再继续回填历史。
class HitLogSynchronizer {
  HitLogSynchronizer({
    required this.deviceId,
    required this.client,
    required this.store,
  });

  final String deviceId;
  final HitLogProtocolClient client;
  final HitLogStore store;
  Future<void>? _running;

  /// 两个 UI 入口可以同时触发，复用当前这一次同步。任何失败保留最后已提交页。
  Future<void> sync({
    required HitLogPageCommitted onPageCommitted,
    bool Function()? sessionIsCurrent,
  }) {
    void checkSession() {
      if (sessionIsCurrent?.call() == false) throw const HitLogSessionEnded();
    }

    return _running ??= _readAllPages(
      onPageCommitted,
      checkSession,
    ).whenComplete(() => _running = null);
  }

  Future<void> _readAllPages(
    HitLogPageCommitted onPageCommitted,
    void Function() checkSession,
  ) async {
    checkSession();
    // 在联系设备前记住缓存世代。收到页后才读取会遗漏其他页面刚完成的世代切换。
    var cachedGeneration = await store.readCurrentGeneration(deviceId);
    checkSession();
    var bounds = await client.getBounds();
    // 每次响应都可能碰到重置或淘汰。几次仍不稳定时交给用户下次重试。
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        checkSession();
        await _readGeneration(bounds, cachedGeneration, (generation) async {
          cachedGeneration = generation;
          await onPageCommitted(generation);
        }, checkSession);
        return;
      } on _RetryFromBounds catch (retry) {
        bounds = retry.bounds;
      }
    }
    throw StateError('日志范围多次变化，请重试同步');
  }

  Future<void> _readGeneration(
    HitLogBounds bounds,
    BigInt? cachedGeneration,
    HitLogPageCommitted onPageCommitted,
    void Function() checkSession,
  ) async {
    final generation = bounds.generation;
    var cursor = await store.readCursor(deviceId, generation);
    if (cursor != null && cachedGeneration != generation) {
      // 合同规定重置会创建全新的世代。已经归档的世代不能再次成为当前世代。
      throw StateError('相框返回已归档的日志世代，请重新连接后同步');
    }

    Future<void> commit(HitLogCursor next, [HitLogPage? page]) async {
      // 旧会话等待响应时可能断开并重连。即使现在已连接，迟到的页也须作废。
      checkSession();
      await store.commitPage(
        deviceId: deviceId,
        generation: generation,
        blocks: page?.blocks ?? const [],
        expectedCurrentGeneration: cachedGeneration,
        expectedCursor: cursor,
        cursor: next,
      );
      cachedGeneration = generation;
      cursor = next;
      await onPageCommitted(generation);
      checkSession();
    }

    if (bounds.isEmpty) {
      // 全新世代也可能是空日志，保存世代才能标识手机上已有的旧世代记录。
      if (cursor == null) {
        await commit((latestSequence: 0, nextBackfillSequence: 0));
      } else if (cursor!.nextBackfillSequence != 0) {
        await commit((
          latestSequence: cursor!.latestSequence,
          nextBackfillSequence: 0,
        ));
      }
      return;
    }

    if (cursor == null || cursor!.latestSequence == 0) {
      checkSession();
      final first = await _requestPage(
        bounds,
        HitLogDirection.descending,
        bounds.newestSequence,
        bounds.oldestSequence,
      );
      if (first.status == HitLogStatus.expired) {
        throw _RetryFromBounds(first.page.bounds);
      }
      final page = first.page;
      await commit((
        latestSequence: page.blocks.firstOrNull?.sequence ?? 0,
        nextBackfillSequence: page.nextSequence,
      ), page);
      // 以本轮最初的最新块为增量上界，新写入的块可由下次同步取到。
      if (page.blocks.isEmpty) return;
    }

    while (cursor!.latestSequence < bounds.newestSequence) {
      checkSession();
      final first = math.max(cursor!.latestSequence + 1, bounds.oldestSequence);
      final result = await _requestPage(
        bounds,
        HitLogDirection.ascending,
        first,
        bounds.newestSequence,
      );
      if (result.status == HitLogStatus.expired) {
        throw _RetryFromBounds(result.page.bounds);
      }
      final page = result.page;
      await commit((
        latestSequence: page.nextSequence == 0
            ? bounds.newestSequence
            : page.nextSequence - 1,
        nextBackfillSequence: cursor!.nextBackfillSequence,
      ), page);
    }

    while (cursor!.nextBackfillSequence != 0) {
      checkSession();
      final from = cursor!.nextBackfillSequence;
      if (from < bounds.oldestSequence) {
        // 设备只从最旧端滚动淘汰，倒序越界表示剩下的旧块全被覆盖。
        await commit((
          latestSequence: cursor!.latestSequence,
          nextBackfillSequence: 0,
        ));
        return;
      }
      final result = await _requestPage(
        bounds,
        HitLogDirection.descending,
        from,
        bounds.oldestSequence,
      );
      final page = result.page;
      await commit((
        latestSequence: cursor!.latestSequence,
        nextBackfillSequence: page.nextSequence,
      ), page);
    }
  }

  Future<HitLogPageResult> _requestPage(
    HitLogBounds bounds,
    HitLogDirection direction,
    int from,
    int to,
  ) async {
    final result = await client.readPage(
      HitLogPageRequest(
        generation: bounds.generation,
        fromSequence: from,
        toSequence: to,
        direction: direction,
      ),
    );
    if (result.status == HitLogStatus.reset) {
      throw _RetryFromBounds(result.page.bounds);
    }
    return result;
  }
}

class _RetryFromBounds implements Exception {
  const _RetryFromBounds(this.bounds);
  final HitLogBounds bounds;
}
