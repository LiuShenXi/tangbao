import { readdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';
import pg, { type Pool as PgPool, type PoolClient, type QueryResultRow } from 'pg';

export type SqlExecutor = Pick<PoolClient, 'query'>;

export class PostgresDatabase {
  private readonly pool: PgPool;

  public constructor(connectionString: string) {
    this.pool = new pg.Pool({ connectionString, max: 12, allowExitOnIdle: true });
  }

  public async query<T extends QueryResultRow>(text: string, values: readonly unknown[] = []) {
    return this.pool.query<T>(text, [...values]);
  }

  public async transaction<T>(operation: (client: PoolClient) => Promise<T>): Promise<T> {
    const client = await this.pool.connect();
    try {
      await client.query('BEGIN');
      const result = await operation(client);
      await client.query('COMMIT');
      return result;
    } catch (error) {
      await client.query('ROLLBACK').catch(() => undefined);
      throw error;
    } finally {
      client.release();
    }
  }

  public async migrate(migrationsDirectory: string): Promise<void> {
    await this.transaction(async (client) => {
      await client.query('SELECT pg_advisory_xact_lock($1)', [7_254_001]);
      await client.query('CREATE TABLE IF NOT EXISTS relay_schema_migrations (name varchar(255) PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())');
      const names = (await readdir(migrationsDirectory)).filter((name) => /^\d+_.+\.sql$/.test(name)).sort();
      for (const name of names) {
        const existing = await client.query<{ name: string }>('SELECT name FROM relay_schema_migrations WHERE name = $1', [name]);
        if (existing.rowCount !== 0) continue;
        const sql = await readFile(join(migrationsDirectory, name), 'utf8');
        await client.query(sql);
        await client.query('INSERT INTO relay_schema_migrations (name) VALUES ($1)', [name]);
      }
    });
  }

  public async close(): Promise<void> {
    await this.pool.end();
  }
}
