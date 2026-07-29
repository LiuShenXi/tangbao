import {
  PersistenceFailure,
  PersistenceGateway,
  PersistenceRow,
  SCHEMA_V1_SQL,
  SCHEMA_V2_SQL,
  SCHEMA_V3_SQL,
  SCHEMA_V4_SQL,
  SCHEMA_V5_SQL,
  SCHEMA_V6_SQL,
  SCHEMA_V7_SQL,
  TANGBAO_SCHEMA_VERSION
} from './PersistenceContracts';

/** Runs the only supported migration. It never deletes or recreates a database. */
export async function migrateTangbaoSchema(database: PersistenceGateway): Promise<void> {
  const rows = await database.query('PRAGMA user_version');
  const version = readUserVersion(rows);
  if (version !== 0 && version !== 1 && version !== 2 && version !== 3 && version !== 4 && version !== 5 && version !== 6 && version !== TANGBAO_SCHEMA_VERSION) {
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
    // A device can retain a partially migrated database while user_version is
    // still zero (for example when a prior process stopped between ALTERs and
    // the final PRAGMA). Check each additive column instead of re-running an
    // ALTER TABLE that would reject an already-existing column.
    await ensureColumn(database, 'messages', 'stream_owner', SCHEMA_V2_SQL[0]);
    await ensureColumn(database, 'attachments', 'thumbnail_path', SCHEMA_V3_SQL[0]);
    await ensureColumn(database, 'attachments', 'width', SCHEMA_V3_SQL[1]);
    await ensureColumn(database, 'attachments', 'height', SCHEMA_V3_SQL[2]);
    await ensureColumn(database, 'attachments', 'byte_size', SCHEMA_V3_SQL[3]);
    await ensureColumn(database, 'messages', 'reasoning_summary', SCHEMA_V4_SQL[0]);
    for (let index = 1; index < SCHEMA_V4_SQL.length; index += 1) {
      await database.execute(SCHEMA_V4_SQL[index]);
    }
    await ensureColumn(database, 'relay_jobs', 'user_message_id', SCHEMA_V5_SQL[0]);
    await ensureColumn(database, 'relay_jobs', 'upload_ids', SCHEMA_V5_SQL[1]);
    await ensureColumn(database, 'relay_jobs', 'acknowledged_at', SCHEMA_V5_SQL[2]);
    await database.execute(SCHEMA_V5_SQL[3]);
    if (version < 6) {
      for (let index = 0; index < SCHEMA_V6_SQL.length; index += 1) {
        await database.execute(SCHEMA_V6_SQL[index]);
      }
    }
    await ensureColumn(database, 'relay_jobs', 'cancel_requested', SCHEMA_V7_SQL[0]);
    if (version !== TANGBAO_SCHEMA_VERSION) {
      await database.execute(`PRAGMA user_version = ${TANGBAO_SCHEMA_VERSION}`);
    }
  });
}

async function ensureColumn(
  database: PersistenceGateway,
  table: 'messages' | 'attachments' | 'relay_jobs',
  column: string,
  alterSql: string
): Promise<void> {
  const rows = await database.query('PRAGMA table_info(' + table + ')');
  for (let index = 0; index < rows.length; index += 1) {
    if (rows[index].get('name') === column) {
      return;
    }
  }
  // Any failure here is a real schema/storage failure. It must reach the
  // transaction boundary rather than being mistaken for an already-applied
  // migration and leaving the database in a poisoned partial state.
  await database.execute(alterSql);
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
