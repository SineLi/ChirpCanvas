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

/// 缓存按设备、世代和块序号去重。游标与一整页共用 SQLite 事务。
class HitLogStore {
  HitLogStore._(this._database);

  final Database _database;

  static Future<HitLogStore> open(DatabaseFactory factory, String path) async {
    final database = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE hit_blocks (
              device TEXT NOT NULL,
              generation TEXT NOT NULL,
              sequence INTEGER NOT NULL,
              raw BLOB NOT NULL,
              PRIMARY KEY (device, generation, sequence)
            )
          ''');
          await db.execute('''
            CREATE TABLE hit_cursors (
              device TEXT NOT NULL,
              generation TEXT NOT NULL,
              latest_sequence INTEGER NOT NULL,
              next_backfill_sequence INTEGER NOT NULL,
              PRIMARY KEY (device, generation)
            )
          ''');
          await db.execute('''
            CREATE TABLE hit_current_generations (
              device TEXT NOT NULL PRIMARY KEY,
              generation TEXT NOT NULL
            )
          ''');
        },
      ),
    );
    return HitLogStore._(database);
  }

  Future<void> close() => _database.close();

  Future<HitLogCursor?> readCursor(String deviceId, BigInt generation) =>
      _readCursor(_database, deviceId, generation.toString());

  Future<HitLogCursor?> _readCursor(
    DatabaseExecutor db,
    String deviceId,
    String generation,
  ) async {
    final rows = await db.query(
      'hit_cursors',
      where: 'device = ? AND generation = ?',
      whereArgs: [deviceId, generation],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return (
      latestSequence: row['latest_sequence'] as int,
      nextBackfillSequence: row['next_backfill_sequence'] as int,
    );
  }

  Future<StoredHitLog> readLog(String deviceId) =>
      _database.transaction((transaction) async {
        final current = await transaction.query(
          'hit_current_generations',
          columns: ['generation'],
          where: 'device = ?',
          whereArgs: [deviceId],
        );
        final rows = await transaction.query(
          'hit_blocks',
          columns: ['generation', 'raw'],
          where: 'device = ?',
          whereArgs: [deviceId],
          orderBy: 'generation, sequence',
        );
        return StoredHitLog(
          generation: current.isEmpty
              ? null
              : BigInt.parse(current.single['generation'] as String),
          blocks: List.unmodifiable([
            for (final row in rows)
              StoredHitLogBlock(
                BigInt.parse(row['generation'] as String),
                HitLogBlock.decode(row['raw'] as Uint8List),
              ),
          ]),
        );
      });

  Future<void> commitPage({
    required String deviceId,
    required BigInt generation,
    required Iterable<HitLogBlock> blocks,
    required HitLogCursor? expectedCursor,
    required HitLogCursor cursor,
  }) => _database.transaction((transaction) async {
    final generationId = generation.toString();
    final savedCursor = await _readCursor(transaction, deviceId, generationId);
    // 同设备的另一次读取如果先提交了，旧请求须重新读取游标，避免回退。
    if (savedCursor != expectedCursor) {
      throw StateError('日志游标已更新，请重试同步');
    }
    for (final block in blocks) {
      final existing = await transaction.query(
        'hit_blocks',
        columns: ['raw'],
        where: 'device = ? AND generation = ? AND sequence = ?',
        whereArgs: [deviceId, generationId, block.sequence],
      );
      if (existing.isEmpty) {
        await transaction.insert('hit_blocks', {
          'device': deviceId,
          'generation': generationId,
          'sequence': block.sequence,
          'raw': block.bytes,
        });
      } else if (!listEquals(
        existing.single['raw'] as Uint8List,
        block.bytes,
      )) {
        // 固件合同规定已提交块不可改。发现不同内容就回滚整页和游标。
        throw const FormatException('相同日志块序号返回了不同数据');
      }
    }
    await transaction.insert('hit_cursors', {
      'device': deviceId,
      'generation': generationId,
      'latest_sequence': cursor.latestSequence,
      'next_backfill_sequence': cursor.nextBackfillSequence,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await transaction.insert('hit_current_generations', {
      'device': deviceId,
      'generation': generationId,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  });
}
