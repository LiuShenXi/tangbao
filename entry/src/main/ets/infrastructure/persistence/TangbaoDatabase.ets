import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import {
  PersistenceFailure,
  PersistenceGateway,
  PersistenceRow,
  SqlValue,
  TANGBAO_DATABASE_NAME
} from './PersistenceContracts';
import { migrateTangbaoSchema } from './PersistenceSchema';

const NUMERIC_COLUMNS: Array<string> = [
  'user_version',
  'created_at',
  'updated_at',
  'width',
  'height',
  'byte_size',
  'citation_start',
  'citation_end',
  'input_tokens',
  'output_tokens',
  'total_tokens',
  // Relay-job cursors and revisions are SQLite INTEGER values. Reading them
  // through getString() throws on API-24's RDB bridge and used to abort the
  // first replay event before the cursor or UI could advance.
  'profile_revision',
  'last_applied_seq',
  'acknowledged_at',
  // v7 records pre-bind cancellation as a SQLite INTEGER. Treating this as
  // getString() makes a valid 0/1 fail RelayJobBinding validation, which blocks
  // event application, Stop, and cold-start replay on API-24 devices.
  'cancel_requested',
  'attempt_count',
  'next_attempt_at',
  // SQLite aliases aggregate expressions by the user-selected name. Keep the
  // recovery COUNT(*) result numeric instead of attempting getString().
  'count'
];

/**
 * The sole relationalStore owner. All mutating operations run through one
 * asynchronous queue so independent UI actions cannot interleave a database
 * transaction. Native errors are reduced to PersistenceFailure before they
 * cross the infrastructure boundary.
 */
export class TangbaoDatabase implements PersistenceGateway {
  private readonly context: common.Context;
  private readonly databaseName: string;
  private store: relationalStore.RdbStore | undefined = undefined;
  private initialization: Promise<void> | undefined = undefined;
  private writeTail: Promise<void> = Promise.resolve();
  private activeTransaction: relationalStore.Transaction | undefined = undefined;

  constructor(context: common.Context, databaseName: string = TANGBAO_DATABASE_NAME) {
    this.context = context;
    this.databaseName = databaseName;
  }

  async initialize(): Promise<void> {
    if (this.initialization === undefined) {
      this.initialization = this.openAndMigrate();
    }
    return this.initialization;
  }

  async execute(sql: string, args?: Array<SqlValue>): Promise<void> {
    try {
      const transaction = this.activeTransaction;
      if (transaction !== undefined) {
        if (args === undefined) {
          await transaction.execute(sql);
        } else {
          await transaction.execute(sql, args);
        }
        return;
      }
      const store = await this.requireStore();
      if (args === undefined) {
        await store.executeSql(sql);
      } else {
        await store.executeSql(sql, args);
      }
    } catch (_) {
      throw new PersistenceFailure('storage_failure');
    }
  }

  async query(sql: string, args?: Array<SqlValue>): Promise<Array<PersistenceRow>> {
    let resultSet: relationalStore.ResultSet | undefined = undefined;
    try {
      const transaction = this.activeTransaction;
      if (transaction !== undefined) {
        resultSet = args === undefined ? await transaction.querySql(sql) : await transaction.querySql(sql, args);
      } else {
        const store = await this.requireStore();
        resultSet = args === undefined ? await store.querySql(sql) : await store.querySql(sql, args);
      }
      return this.readRows(resultSet);
    } catch (_) {
      throw new PersistenceFailure('storage_failure');
    } finally {
      if (resultSet !== undefined) {
        try {
          resultSet.close();
        } catch (_) {
          // The original database operation already has a safe error path.
        }
      }
    }
  }

  async write<T>(operation: () => Promise<T>): Promise<T> {
    const next = this.writeTail.then(operation, operation);
    this.writeTail = next.then(
      (): void => {},
      (): void => {}
    );
    return next;
  }

  async transaction<T>(operation: () => Promise<T>): Promise<T> {
    return this.write(async (): Promise<T> => {
      let transaction: relationalStore.Transaction | undefined = undefined;
      try {
        const store = await this.requireStore();
        transaction = await store.createTransaction();
        this.activeTransaction = transaction;
        const result = await operation();
        await transaction.commit();
        return result;
      } catch (_) {
        if (transaction !== undefined) {
          try {
            await transaction.rollback();
          } catch (_) {
            // The caller still receives the original, sanitized failure.
          }
        }
        throw new PersistenceFailure('storage_failure');
      } finally {
        this.activeTransaction = undefined;
      }
    });
  }

  private async openAndMigrate(): Promise<void> {
    try {
      const config: relationalStore.StoreConfig = {
        name: this.databaseName,
        securityLevel: relationalStore.SecurityLevel.S3,
        // Never let the platform rebuild a damaged store and silently erase chat history.
        allowRebuild: false
      };
      this.store = await relationalStore.getRdbStore(this.context, config);
      await migrateTangbaoSchema(this);
    } catch (_) {
      throw new PersistenceFailure('storage_failure');
    }
  }

  private async requireStore(): Promise<relationalStore.RdbStore> {
    if (this.store !== undefined) {
      return this.store;
    }
    await this.initialize();
    if (this.store === undefined) {
      throw new PersistenceFailure('storage_failure');
    }
    return this.store;
  }

  private readRows(resultSet: relationalStore.ResultSet): Array<PersistenceRow> {
    const rows: Array<PersistenceRow> = [];
    const columnNames = resultSet.columnNames;
    while (resultSet.goToNextRow()) {
      const row: PersistenceRow = new Map<string, SqlValue>();
      for (let index = 0; index < columnNames.length; index += 1) {
        const columnName = columnNames[index];
        if (resultSet.isColumnNull(index)) {
          row.set(columnName, null);
        } else if (isNumericColumn(columnName)) {
          row.set(columnName, resultSet.getLong(index));
        } else {
          row.set(columnName, resultSet.getString(index));
        }
      }
      rows.push(row);
    }
    return rows;
  }

}

function isNumericColumn(columnName: string): boolean {
  return NUMERIC_COLUMNS.indexOf(columnName) >= 0;
}
