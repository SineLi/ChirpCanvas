import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { MethodCall, MethodCallHandler, MethodResult } from '@ohos/flutter_ohos';

// 仅为 Dart 的逐窗缓存提供应用沙箱内的 SQL 事务，不需要设备权限。
export class HitLogChannel implements MethodCallHandler {
  private readonly context: common.UIAbilityContext;
  private database?: relationalStore.RdbStore;
  private transaction?: relationalStore.Transaction;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  async close(): Promise<void> {
    const transaction = this.transaction;
    const database = this.database;
    this.transaction = undefined;
    this.database = undefined;
    try {
      await transaction?.rollback();
    } finally {
      await database?.close();
    }
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'open':
          // 热重启可能复用引擎，先收尾旧 Dart 会话留下的连接。
          await this.close();
          this.database = await relationalStore.getRdbStore(this.context, {
            name: 'chirpcanvas_hit_log.db',
            securityLevel: relationalStore.SecurityLevel.S1
          });
          break;
        case 'close':
          await this.close();
          break;
        case 'begin':
          if (!this.database || this.transaction) {
            throw new Error('识别记录数据库未就绪');
          }
          this.transaction = await this.database.createTransaction({
            transactionType: relationalStore.TransactionType.IMMEDIATE
          });
          break;
        case 'commit':
          await this.activeTransaction().commit();
          this.transaction = undefined;
          break;
        case 'rollback': {
          const transaction = this.transaction;
          this.transaction = undefined;
          await transaction?.rollback();
          break;
        }
        case 'execute':
          await this.activeTransaction().execute(
            call.argument('sql') as string,
            call.argument('args') as Array<relationalStore.ValueType>
          );
          break;
        case 'query':
          result.success(await this.query(
            call.argument('sql') as string,
            call.argument('args') as Array<relationalStore.ValueType>
          ));
          return;
        default:
          result.notImplemented();
          return;
      }
      result.success(null);
    } catch (error) {
      result.error('hit_log_database', `${error}`, null);
    }
  }

  private activeTransaction(): relationalStore.Transaction {
    if (!this.transaction) throw new Error('识别记录事务尚未开始');
    return this.transaction;
  }

  private async query(
    sql: string, args: Array<relationalStore.ValueType>
  ): Promise<Array<Map<string, relationalStore.ValueType>>> {
    const result = await this.activeTransaction().querySql(sql, args);
    try {
      const names = result.columnNames;
      const rows: Array<Map<string, relationalStore.ValueType>> = [];
      while (result.goToNextRow()) {
        const row = new Map<string, relationalStore.ValueType>();
        for (let index = 0; index < names.length; index++) {
          row.set(names[index], result.getValue(index));
        }
        rows.push(row);
      }
      return rows;
    } finally {
      result.close();
    }
  }
}
