import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { loadConfig } from './config.js';
import { PostgresDatabase } from './db.js';

const config = loadConfig();
const database = new PostgresDatabase(config.databaseUrl);
const here = dirname(fileURLToPath(import.meta.url));

try {
  await database.migrate(join(here, '..', 'migrations'));
} finally {
  await database.close();
}
