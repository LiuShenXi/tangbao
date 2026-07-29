import { SessionService } from './auth.js';
import { buildApi } from './app.js';
import { loadConfig } from './config.js';
import { PostgresDatabase } from './db.js';
import { EgressPolicy, UpstreamEgress } from './egress.js';
import { JobService } from './jobs.js';
import { JsonSafeLogger } from './logging.js';
import { ProfileService } from './profiles.js';
import { EncryptedUploadStore } from './uploads.js';

const config = loadConfig();
const database = new PostgresDatabase(config.databaseUrl);
const logger = new JsonSafeLogger();
const egress = new UpstreamEgress(new EgressPolicy(config.allowedProviderHosts, undefined, config.trustedInternalProviderHosts));
const profiles = new ProfileService(database, config.keyring, egress);
const sessions = new SessionService(database, config.sessionSecret, config.accessTokenTtlSeconds, config.refreshTokenTtlDays);
const jobs = new JobService(database, profiles, config.keyring, config.fingerprintKey, config.jobRetentionMs, config.leaseMs, config.jobMaxMs);
const uploads = new EncryptedUploadStore(database, config.keyring, config.uploadDir, config.maxUploadBytes, config.uploadRetentionMs);
await uploads.initialize();
const app = await buildApi({ config, sessions, profiles, jobs, uploads, logger });

const close = async (): Promise<void> => {
  await app.close();
  await database.close();
};
process.once('SIGTERM', () => { void close(); });
process.once('SIGINT', () => { void close(); });
await app.listen({ host: config.bindAddress, port: config.port });
