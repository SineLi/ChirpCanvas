import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart';

import 'hit_log_block.dart';
import 'hit_log_store.dart';

bool get usesLocalHitLog => true;

Future<HitLogStore> openLocalHitLog() =>
    openBrowserHitLog('chirpcanvas_hit_log');

const _blocks = 'hit_blocks';
const _metadata = 'hit_metadata';
const _deviceIndex = 'device';

@JS()
extension type _BrowserBlock._(JSObject _) implements JSObject {
  external factory _BrowserBlock({
    String device,
    String generation,
    int sequence,
    JSUint8Array raw,
  });

  external String get generation;
  external JSUint8Array get raw;
}

@JS()
extension type _BrowserCursor._(JSObject _) implements JSObject {
  external factory _BrowserCursor({int latest, int backfill});

  external int get latest;
  external int get backfill;
}

Future<HitLogStore> openBrowserHitLog(String name) async {
  final opened = Completer<HitLogStore>();
  final request = window.indexedDB.open(name, 1);
  request.onupgradeneeded = ((Event _) {
    final database = request.result as IDBDatabase;
    database
        .createObjectStore(
          _blocks,
          IDBObjectStoreParameters(
            keyPath: ['device'.toJS, 'generation'.toJS, 'sequence'.toJS].toJS,
          ),
        )
        .createIndex(_deviceIndex, 'device'.toJS);
    database.createObjectStore(_metadata);
  }).toJS;
  request.onblocked = ((Event _) {
    if (!opened.isCompleted) {
      opened.completeError(StateError('请关闭旧版相框网页后重试'));
    }
  }).toJS;
  request.onerror = ((Event _) {
    if (!opened.isCompleted) {
      opened.completeError(StateError(request.error!.message));
    }
  }).toJS;
  request.onsuccess = ((Event _) {
    final database = request.result as IDBDatabase;
    if (opened.isCompleted) {
      database.close();
      return;
    }
    database.onversionchange = ((Event _) => database.close()).toJS;
    opened.complete(_BrowserHitLogStore(database));
  }).toJS;
  return opened.future;
}

/// IndexedDB 以来源隔离缓存。逐窗块、两个游标和当前世代均在同一个事务中写入。
class _BrowserHitLogStore implements HitLogStore {
  const _BrowserHitLogStore(this._database);

  final IDBDatabase _database;

  @override
  Future<void> close() async => _database.close();

  Future<T> _transaction<T>(
    String mode,
    Future<T> Function(IDBObjectStore blocks, IDBObjectStore metadata) run,
  ) async {
    final transaction = _database.transaction(
      [_blocks.toJS, _metadata.toJS].toJS,
      mode,
    );
    final finished = Completer<String?>();
    transaction.oncomplete = ((Event _) => finished.complete(null)).toJS;
    transaction.onabort = ((Event _) {
      finished.complete(transaction.error?.message ?? '识别记录事务已取消');
    }).toJS;
    final T result;
    try {
      result = await run(
        transaction.objectStore(_blocks),
        transaction.objectStore(_metadata),
      );
    } catch (_) {
      // Dart 的校验失败也须主动回滚。浏览器若已回滚，保留造成失败的原始错误。
      try {
        transaction.abort();
      } catch (_) {}
      await finished.future;
      rethrow;
    }
    // 单次写入请求成功后事务仍可能回滚，游标推进须等待整笔事务完成。
    final error = await finished.future;
    if (error != null) throw StateError(error);
    return result;
  }

  // 同步完成请求，在 IndexedDB 事件回调仍处于活动事务时安排下一次请求。
  Future<JSAny?> _read(IDBRequest request) {
    final result = Completer<JSAny?>.sync();
    request.onsuccess = ((Event _) => result.complete(request.result)).toJS;
    request.onerror = ((Event _) {
      result.completeError(StateError(request.error!.message));
    }).toJS;
    return result.future;
  }

  JSArray<JSString> _cursorKey(String device, String generation) =>
      [device.toJS, generation.toJS].toJS;

  Future<BigInt?> _readCurrentGeneration(
    IDBObjectStore metadata,
    String device,
  ) async {
    // 当前世代使用设备 ID 字符串作键，各世代游标使用数组作键。
    final saved = await _read(metadata.get(device.toJS)) as JSString?;
    return saved == null ? null : BigInt.parse(saved.toDart);
  }

  @override
  Future<BigInt?> readCurrentGeneration(String deviceId) => _transaction(
    'readonly',
    (_, metadata) => _readCurrentGeneration(metadata, deviceId),
  );

  Future<HitLogCursor?> _readCursor(
    IDBObjectStore metadata,
    String device,
    String generation,
  ) async {
    final saved = await _read(metadata.get(_cursorKey(device, generation)));
    if (saved == null) return null;
    final cursor = saved as _BrowserCursor;
    return (
      latestSequence: cursor.latest,
      nextBackfillSequence: cursor.backfill,
    );
  }

  @override
  Future<HitLogCursor?> readCursor(String deviceId, BigInt generation) =>
      _transaction(
        'readonly',
        (_, metadata) => _readCursor(metadata, deviceId, '$generation'),
      );

  @override
  Future<StoredHitLog> readLog(String deviceId) =>
      _transaction('readonly', (blocks, metadata) async {
        final generation = await _readCurrentGeneration(metadata, deviceId);
        final rows =
            await _read(blocks.index(_deviceIndex).getAll(deviceId.toJS))
                as JSArray<_BrowserBlock>;
        return StoredHitLog(
          generation: generation,
          blocks: List.unmodifiable([
            for (final row in rows.toDart)
              StoredHitLogBlock(
                BigInt.parse(row.generation),
                HitLogBlock.decode(row.raw.toDart),
              ),
          ]),
        );
      });

  @override
  Future<void> clearLocalHistory() => _transaction('readwrite', (
    blocks,
    metadata,
  ) async {
    blocks.clear();
    final keys = await _read(metadata.getAllKeys()) as JSArray<JSAny?>;
    for (final key in keys.toDart) {
      // String keys store the current generation. Only array keys are cursors.
      if (!key.isA<JSArray>()) continue;
      final cursor = await _read(metadata.get(key)) as _BrowserCursor;
      if (cursor.backfill != 0) {
        metadata.put(_BrowserCursor(latest: cursor.latest, backfill: 0), key);
      }
    }
  });

  @override
  Future<void> commitPage({
    required String deviceId,
    required BigInt generation,
    required Iterable<HitLogBlock> blocks,
    required BigInt? expectedCurrentGeneration,
    required HitLogCursor? expectedCursor,
    required HitLogCursor cursor,
  }) => _transaction('readwrite', (blockStore, metadata) async {
    final generationId = '$generation';
    verifyHitLogGeneration(
      await _readCurrentGeneration(metadata, deviceId),
      expectedCurrentGeneration,
    );
    verifyHitLogCursor(
      await _readCursor(metadata, deviceId, generationId),
      expectedCursor,
    );
    for (final block in blocks) {
      final key = [deviceId.toJS, generationId.toJS, block.sequence.toJS].toJS;
      final saved = await _read(blockStore.get(key));
      if (saved != null) {
        verifyHitLogBlock((saved as _BrowserBlock).raw.toDart, block.bytes);
        continue;
      }
      blockStore.add(
        _BrowserBlock(
          device: deviceId,
          generation: generationId,
          sequence: block.sequence,
          // 解码器暴露只读视图，Dart 调试编译器需要可转换的 Uint8List。
          raw: Uint8List.fromList(block.bytes).toJS,
        ),
      );
    }
    metadata.put(
      _BrowserCursor(
        latest: cursor.latestSequence,
        backfill: cursor.nextBackfillSequence,
      ),
      _cursorKey(deviceId, generationId),
    );
    metadata.put(generationId.toJS, deviceId.toJS);
  });
}
