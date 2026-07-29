import { loadConfig } from './config.js';
import { PostgresDatabase } from './db.js';
import { EgressPolicy, UpstreamEgress } from './egress.js';
import { JobService } from './jobs.js';
import { JsonSafeLogger } from './logging.js';
import { ProfileService } from './profiles.js';
import { EncryptedUploadStore } from './uploads.js';
import { RelayWorker } from './worker-service.js';

const config = loadConfig();
const database = new PostgresDatabase(config.databaseUrl);
const logger = new JsonSafeLogger();
const egress = new UpstreamEgress(new EgressPolicy(config.allowedProviderHosts, undefined, config.trustedInternalProviderHosts));
const profiles = new ProfileService(database, config.keyring, egress);
const jobs = new JobService(database, profiles, config.keyring, config.fingerprintKey, config.jobRetentionMs, config.leaseMs, config.jobMaxMs);
const uploads = new EncryptedUploadStore(database, config.keyring, config.uploadDir, config.maxUploadBytes, config.uploadRetentionMs);
const worker = new RelayWorker(jobs, uploads, egress, config, logger);

await uploads.initialize();
let stopping = false;
process.once('SIGTERM', () => { stopping = true; });
process.once('SIGINT', () => { stopping = true; });

try {
  while (!stopping) {
    await worker.recoverAndReap();
    const worked = await worker.runOne();
    if (!worked) await delay(250);
  }
} finally {
  await database.close();
}

function delay(milliseconds: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}
