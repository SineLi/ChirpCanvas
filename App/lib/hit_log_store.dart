import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'hit_log_block.dart';

/// 两个方向独立保存。增量记录已读到哪块，回填记录下次要请求哪块。
typedef HitLogCursor = ({int latestSequence, int nextBackfillSequence});

class StoredHitLogBlock {
  const StoredHitLogBlock(this.generation, this.block);

  final BigInt generation;
  final HitLogBlock block;
}

class StoredHitLog {
  const StoredHitLog({required this.generation, required this.blocks});

  final BigInt? generation;
  final List<StoredHitLogBlock> blocks;
}

/// 同步器只依赖这些操作。每次提交须原子写入整页、游标和当前世代。
abstract interface class HitLogStore {
  static Future<HitLogStore> open(DatabaseFactory factory, String path) async {
    final database = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => SqlHitLogStore.createTables(_SqfliteCommands(db)),
      ),
    );
    return SqlHitLogStore(_SqfliteDatabase(database));
  }

  Future<void> close();
  Future<BigInt?> readCurrentGeneration(String deviceId);
  Future<HitLogCursor?> readCursor(String deviceId, BigInt generation);
  Future<StoredHitLog> readLog(String deviceId);

  /// Delete cached records for all frames and stop backfill. Keep the forward
  /// cursors so that later syncs only fetch blocks beyond what was seen.
  Future<void> clearLocalHistory();

  Future<void> commitPage({
    required String deviceId,
    required BigInt generation,
    required Iterable<HitLogBlock> blocks,
    required BigInt? expectedCurrentGeneration,
    required HitLogCursor? expectedCursor,
    required HitLogCursor cursor,
  });
}

/// 另一个标签页如果先换了世代，旧请求不得把当前世代切回去。
void verifyHitLogGeneration(BigInt? saved, BigInt? expected) {
  if (saved != expected) throw StateError('日志世代已更新，请重试同步');
}

/// 同设备的另一次读取如果先提交了，旧请求须重新读取游标，避免回退。
void verifyHitLogCursor(HitLogCursor? saved, HitLogCursor? expected) {
  if (saved != expected) throw StateError('日志游标已更新，请重试同步');
}

/// 固件合同规定已提交块不可改。发现不同内容时，存储端须回滚整页和游标。
void verifyHitLogBlock(Uint8List existing, Uint8List incoming) {
  if (!listEquals(existing, incoming)) {
    throw const FormatException('相同日志块序号返回了不同数据');
  }
}

/// Android sqflite 与鸿蒙系统 RDB 共用同一套 SQL，只适配这两种操作。
abstract interface class HitLogSqlCommands {
  Future<List<Map<String, Object?>>> query(String sql, List<Object?> args);
  Future<void> execute(String sql, [List<Object?> args = const []]);
}

abstract interface class HitLogSqlDatabase {
  Future<T> transaction<T>(Future<T> Function(HitLogSqlCommands) run);
  Future<void> close();
}

class _SqfliteCommands implements HitLogSqlCommands {
  const _SqfliteCommands(this._executor);

  final DatabaseExecutor _executor;

  @override
  Future<List<Map<String, Object?>>> query(String sql, List<Object?> args) =>
      _executor.rawQuery(sql, args);

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) =>
      _executor.execute(sql, args);
}

class _SqfliteDatabase implements HitLogSqlDatabase {
  const _SqfliteDatabase(this._database);

  final Database _database;

  @override
  Future<T> transaction<T>(Future<T> Function(HitLogSqlCommands) run) =>
      _database.transaction(
        (transaction) => run(_SqfliteCommands(transaction)),
      );

  @override
  Future<void> close() => _database.close();
}

/// 原始块保留 BLOB，64 位世代使用十进制字符串，避免跨平台整数精度损失。
class SqlHitLogStore implements HitLogStore {
  SqlHitLogStore(this._database);

  final HitLogSqlDatabase _database;
  static const _readBatchSize = 512;

  static Future<void> createTables(HitLogSqlCommands db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hit_blocks (
        device TEXT NOT NULL,
        generation TEXT NOT NULL,
        sequence INTEGER NOT NULL,
        raw BLOB NOT NULL,
        PRIMARY KEY (device, generation, sequence)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hit_cursors (
        device TEXT NOT NULL,
        generation TEXT NOT NULL,
        latest_sequence INTEGER NOT NULL,
        next_backfill_sequence INTEGER NOT NULL,
        PRIMARY KEY (device, generation)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS hit_current_generations (
        device TEXT NOT NULL PRIMARY KEY,
        generation TEXT NOT NULL
      )
    ''');
  }

  @override
  Future<void> close() => _database.close();

  @override
  Future<BigInt?> readCurrentGeneration(String deviceId) =>
      _database.transaction((db) => _readCurrentGeneration(db, deviceId));

  Future<BigInt?> _readCurrentGeneration(
    HitLogSqlCommands db,
    String deviceId,
  ) async {
    final rows = await db.query(
      'SELECT generation FROM hit_current_generations WHERE device = ?',
      [deviceId],
    );
    return rows.isEmpty
        ? null
        : BigInt.parse(rows.single['generation'] as String);
  }

  @override
  Future<HitLogCursor?> readCursor(String deviceId, BigInt generation) =>
      _database.transaction((db) => _readCursor(db, deviceId, '$generation'));

  Future<HitLogCursor?> _readCursor(
    HitLogSqlCommands db,
    String deviceId,
    String generation,
  ) async {
    final rows = await db.query(
      'SELECT latest_sequence, next_backfill_sequence FROM hit_cursors '
      'WHERE device = ? AND generation = ?',
      [deviceId, generation],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return (
      latestSequence: row['latest_sequence'] as int,
      nextBackfillSequence: row['next_backfill_sequence'] as int,
    );
  }

  @override
  Future<StoredHitLog> readLog(String deviceId) => _database.transaction((
    transaction,
  ) async {
    final current = await _readCurrentGeneration(transaction, deviceId);
    final blocks = <StoredHitLogBlock>[];
    // 鸿蒙一次查询有行数上限。分批仍留在同一事务中，避免中途混入新页。
    while (true) {
      final rows = await transaction.query(
        'SELECT generation, raw FROM hit_blocks WHERE device = ? '
        'ORDER BY generation, sequence LIMIT ? OFFSET ?',
        [deviceId, _readBatchSize, blocks.length],
      );
      blocks.addAll(
        rows.map(
          (row) => StoredHitLogBlock(
            BigInt.parse(row['generation'] as String),
            HitLogBlock.decode(row['raw'] as Uint8List),
          ),
        ),
      );
      if (rows.length < _readBatchSize) break;
    }
    return StoredHitLog(generation: current, blocks: List.unmodifiable(blocks));
  });

  @override
  Future<void> clearLocalHistory() => _database.transaction((db) async {
    await db.execute('DELETE FROM hit_blocks');
    await db.execute('UPDATE hit_cursors SET next_backfill_sequence = 0');
  });

  @override
  Future<void> commitPage({
    required String deviceId,
    required BigInt generation,
    required Iterable<HitLogBlock> blocks,
    required BigInt? expectedCurrentGeneration,
    required HitLogCursor? expectedCursor,
    required HitLogCursor cursor,
  }) => _database.transaction((transaction) async {
    final generationId = generation.toString();
    verifyHitLogGeneration(
      await _readCurrentGeneration(transaction, deviceId),
      expectedCurrentGeneration,
    );
    verifyHitLogCursor(
      await _readCursor(transaction, deviceId, generationId),
      expectedCursor,
    );
    for (final block in blocks) {
      final existing = await transaction.query(
        'SELECT raw FROM hit_blocks '
        'WHERE device = ? AND generation = ? AND sequence = ?',
        [deviceId, generationId, block.sequence],
      );
      if (existing.isEmpty) {
        await transaction.execute(
          'INSERT INTO hit_blocks (device, generation, sequence, raw) '
          'VALUES (?, ?, ?, ?)',
          [deviceId, generationId, block.sequence, block.bytes],
        );
      } else {
        verifyHitLogBlock(existing.single['raw'] as Uint8List, block.bytes);
      }
    }
    await transaction.execute(
      'INSERT OR REPLACE INTO hit_cursors '
      '(device, generation, latest_sequence, next_backfill_sequence) '
      'VALUES (?, ?, ?, ?)',
      [
        deviceId,
        generationId,
        cursor.latestSequence,
        cursor.nextBackfillSequence,
      ],
    );
    await transaction.execute(
      'INSERT OR REPLACE INTO hit_current_generations (device, generation) '
      'VALUES (?, ?)',
      [deviceId, generationId],
    );
  });
}
