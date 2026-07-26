import { randomUUID } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const vitest = fileURLToPath(new URL('../node_modules/vitest/vitest.mjs', import.meta.url));
const dockerInfo = spawnSync('docker', ['info', '--format', '{{.ServerVersion}}'], { encoding: 'utf8' });
const dockerReady = dockerInfo.status === 0 && /^\d+\.\d+/.test(dockerInfo.stdout.trim());

if (!dockerReady) {
  process.stdout.write('Skipped disposable PostgreSQL integration: Docker daemon is unavailable.\n');
  const result = spawnSync(process.execPath, [vitest, 'run', 'test/integration'], {
    stdio: 'inherit', env: { ...process.env, RELAY_SKIP_POSTGRES: '1' }
  });
  process.exitCode = result.status ?? 1;
} else {
  const name = `harmony-relay-test-${randomUUID()}`;
  try {
    const started = spawnSync('docker', [
      'run', '--rm', '-d', '--name', name,
      '-e', 'POSTGRES_DB=relay', '-e', 'POSTGRES_USER=relay', '-e', 'POSTGRES_HOST_AUTH_METHOD=trust',
      '-p', '127.0.0.1::5432', 'postgres:16.4-alpine'
    ], { encoding: 'utf8' });
    if (started.status !== 0) throw new Error('postgres_container_start_failed');
    let port;
    for (let attempt = 0; attempt < 30; attempt += 1) {
      const ready = spawnSync('docker', ['exec', name, 'pg_isready', '-U', 'relay', '-d', 'relay'], { encoding: 'utf8' });
      if (ready.status === 0) {
        const mapped = spawnSync('docker', ['port', name, '5432/tcp'], { encoding: 'utf8' }).stdout.trim();
        const match = /:(\d+)\s*$/.exec(mapped);
        if (match?.[1] === undefined) throw new Error('postgres_port_unavailable');
        port = match[1];
        break;
      }
      await new Promise((resolve) => setTimeout(resolve, 1_000));
    }
    if (port === undefined) throw new Error('postgres_not_ready');
    const result = spawnSync(process.execPath, [vitest, 'run', 'test/integration'], {
      stdio: 'inherit',
      env: { ...process.env, RELAY_TEST_DATABASE_URL: `postgres://relay@127.0.0.1:${port}/relay` }
    });
    process.exitCode = result.status ?? 1;
  } finally {
    spawnSync('docker', ['rm', '-f', name], { stdio: 'ignore' });
  }
}
