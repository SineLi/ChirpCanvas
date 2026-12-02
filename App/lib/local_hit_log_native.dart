import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'hit_log_store.dart';

bool get usesLocalHitLog =>
    Platform.isAndroid || Platform.operatingSystem == 'ohos';

Future<HitLogStore> openLocalHitLog() async {
  if (Platform.isAndroid) {
    return HitLogStore.open(databaseFactory, 'chirpcanvas_hit_log.db');
  }
  final database = _HarmonyHitLogDatabase();
  await _HarmonyHitLogDatabase.channel.invokeMethod<void>('open');
  try {
    await database.transaction(SqlHitLogStore.createTables);
    return SqlHitLogStore(database);
  } catch (_) {
    await database.close();
    rethrow;
  }
}

class _HarmonyHitLogDatabase implements HitLogSqlDatabase, HitLogSqlCommands {
  static const channel = MethodChannel('chirpcanvas/hit_log');

  Future<void> _transactionDone = Future.value();

  @override
  Future<T> transaction<T>(Future<T> Function(HitLogSqlCommands) run) async {
    // 平台通道的单次调用不会排整笔事务。等前一笔结束后才开启下一笔，
    // 防止恢复历史和同步同时运行时把不同事务的 SQL 混到一起。
    final previous = _transactionDone;
    final finished = Completer<void>();
    _transactionDone = finished.future;
    await previous;
    try {
      await channel.invokeMethod<void>('begin');
      try {
        final value = await run(this);
        await channel.invokeMethod<void>('commit');
        return value;
      } catch (_) {
        await channel.invokeMethod<void>('rollback');
        rethrow;
      }
    } finally {
      finished.complete();
    }
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String sql,
    List<Object?> args,
  ) async {
    final rows = await channel.invokeListMethod<Map<Object?, Object?>>(
      'query',
      {'sql': sql, 'args': args},
    );
    return [for (final row in rows!) Map<String, Object?>.from(row)];
  }

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) =>
      channel.invokeMethod<void>('execute', {'sql': sql, 'args': args});

  @override
  Future<void> close() async {
    await _transactionDone;
    await channel.invokeMethod<void>('close');
  }
}
