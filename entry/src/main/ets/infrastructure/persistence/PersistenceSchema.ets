import {
  PersistenceFailure,
  PersistenceGateway,
  PersistenceRow,
  SCHEMA_V1_SQL,
  SCHEMA_V2_SQL,
  SCHEMA_V3_SQL,
  TANGBAO_SCHEMA_VERSION
} from './PersistenceContracts';

/** Runs the only supported migration. It never deletes or recreates a database. */
export async function migrateTangbaoSchema(database: PersistenceGateway): Promise<void> {
  const rows = await database.query('PRAGMA user_version');
  const version = readUserVersion(rows);
  if (version !== 0 && version !== 1 && version !== 2 && version !== TANGBAO_SCHEMA_VERSION) {
    throw new PersistenceFailure('migration_unsupported');
  }

  await database.transaction(async (): Promise<void> => {
    if (version === 0) {
      // All v1 DDL is CREATE IF NOT EXISTS. Re-running it safely completes an
      // interrupted first-open without dropping, rebuilding, or overwriting rows.
      for (let index = 0; index < SCHEMA_V1_SQL.length; index += 1) {
        await database.execute(SCHEMA_V1_SQL[index]);
      }
    }
    if (version < 2) {
      for (let index = 0; index < SCHEMA_V2_SQL.length; index += 1) {
        await database.execute(SCHEMA_V2_SQL[index]);
      }
    }
    if (version < 3) {
      for (let index = 0; index < SCHEMA_V3_SQL.length; index += 1) {
        await database.execute(SCHEMA_V3_SQL[index]);
      }
    }
    if (version !== TANGBAO_SCHEMA_VERSION) {
      await database.execute(`PRAGMA user_version = ${TANGBAO_SCHEMA_VERSION}`);
    }
  });
}

function readUserVersion(rows: Array<PersistenceRow>): number {
  if (rows.length !== 1) {
    throw new PersistenceFailure('storage_failure');
  }
  const value = rows[0].get('user_version');
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new PersistenceFailure('storage_failure');
  }
  return value;
}
