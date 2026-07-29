# Harmony relay

`relay/` is the durable, short-retention delivery service for the HarmonyOS
client. The API accepts a user-scoped idempotent turn, while the separate
worker owns the Responses-compatible upstream SSE connection. It stores only
encrypted request snapshots, encrypted upload files, and encrypted normalized
events needed for replay; it is not a chat-history service.

## Local development

Requirements: Node 20.14+, Docker Compose, and OpenSSL. Never reuse a
production key or API credential in this directory.

```bash
cd relay
./scripts/start-local-https.sh -d
```

The script creates ignored `relay/.env` values with fresh, distinct 32-byte
base64 master/session secrets when it is absent. It also creates an ignored
local root CA and a leaf certificate with IP SANs `10.0.2.2` and `127.0.0.1` under
`relay/local-tls/`. Existing files are retained so a debug build can continue
to trust the same CA. The HTTPS proxy is published only as
`127.0.0.1:8443` (or the ignored `.env` value of `RELAY_HTTPS_HOST_PORT`).
The API itself remains private to the Compose network in this local-HTTPS
override.

For an HDC-connected emulator, forward its loopback port to the host loopback
port (replace `<target>` with the HDC target identifier):

```bash
hdc -t <target> rport tcp:8443 tcp:8443
```

Then build the debug HAP with `https://127.0.0.1:8443` and the generated root
CA. The injected CA is deliberately build-local and the generated configuration
resets after the build:

```bash
../scripts/build-macos.sh assembleApp \
  --relay-ingress 'https://127.0.0.1:8443' \
  --relay-ca-pem relay/local-tls/relay-dev-root-ca.crt
```

If an earlier generated leaf certificate lacks either IP SAN, leave the root CA
in place, remove only the ignored leaf pair, and recreate it. This preserves
the trust anchor while issuing the corrected server certificate:

```bash
rm -f relay/local-tls/relay-dev-server.key relay/local-tls/relay-dev-server.crt
./relay/scripts/start-local-https.sh --prepare
```

The local TLS endpoint is solely for this emulator workflow. It is not a
production ingress and must not be exposed beyond loopback. Use the service
with a local mock HTTPS provider when testing profile saves or worker
streaming. Real model credentials are neither needed nor supplied for the
relay's unit and contract tests.

For a non-container process, set the same environment variables and run:

```powershell
npm ci
npm run migrate
npm run dev:api
# In another terminal:
npm run dev:worker
```

The development `migrate` command uses `tsx`; deployed Compose runs the
compiled `start:migrate` entry point, so the production image keeps all dev
dependencies out of its runtime layer.

Required runtime inputs:

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | PostgreSQL database for all authoritative state. |
| `RELAY_MASTER_KEYS` | Comma-separated versioned 32-byte base64 encryption keys, for example `1:<base64>`. The highest version encrypts new data. |
| `RELAY_SESSION_SECRET` | Separate 32-byte base64 HMAC key for access tokens. |
| `RELAY_ALLOWED_PROVIDER_HOSTS` | Required exact, comma-separated provider hostname allowlist. |
| `RELAY_TRUSTED_INTERNAL_PROVIDER_HOSTS` | Optional exact subset of the allowlist, mapped only to the Docker host gateway for an operator-owned same-host HTTPS provider route. |
| `RELAY_UPLOAD_DIR` | Private persistent volume for encrypted temporary image files. |

`RELAY_JOB_RETENTION_DAYS` is bounded to 1 through 7 and defaults to 7.
`RELAY_JOB_MAX_MS` defaults to 30 minutes. The API refuses weak/missing
secrets at startup; `.env` is ignored by git.

## Production Compose and HTTPS ingress

`compose.production.yaml` runs an isolated PostgreSQL volume, API, and worker.
The API binds only to `127.0.0.1:${RELAY_API_HOST_PORT}`; a separately managed
HTTPS reverse proxy is the only public ingress. Generate fresh production
values for `RELAY_POSTGRES_PASSWORD`, `RELAY_MASTER_KEYS`, and
`RELAY_SESSION_SECRET` on the server, then start it with:

```bash
docker compose -f compose.production.yaml up -d --build
```

The proxy must route a dedicated HTTPS origin or path prefix to that loopback
port, preserve `Host` and `X-Forwarded-*` headers, disable proxy buffering,
accept uploads up to 10 MiB, and allow a 35-minute upstream read timeout. Do
not publish PostgreSQL or the relay API directly. A mobile build receives the
public HTTPS ingress (including a path prefix when used) with
`--relay-ingress`; no server secret or provider key belongs in the HAP.

## Mobile API contract

All protected requests use `Authorization: Bearer <access token>`. Error
bodies are always `{ "error": { "code": "safe_token" } }`; they contain no
provider body, URL, key, token, or user text.

| Route | Request | Successful response |
| --- | --- | --- |
| `POST /v1/auth/register` | `{email,password}` | `{accessToken,refreshToken,accessTokenExpiresAt,sessionId}`; expiry is epoch milliseconds. |
| `POST /v1/auth/login` | `{email,password}` | Same session shape. |
| `POST /v1/auth/refresh` | `{refreshToken}` | Rotated session shape. |
| `DELETE /v1/auth/session` | Bearer session | `204`; local client clears its saved refresh token regardless. |
| `GET /v1/model-profiles` | — | `{profiles:[safeProfile]}`. |
| `PUT /v1/model-profiles/{terra|sol|grok}` | `{baseUrl,modelId,displayName,effort,apiKey?}` | `{profile:safeProfile}`. Omitted key retains the encrypted server key; a non-empty key replaces it only after egress validation. |
| `DELETE /v1/model-profiles/{terra|sol|grok}` | — | `204`; removes profile and encrypted key. |
| `POST /v1/uploads` | Raw `image/png`, `image/jpeg`, or `image/webp` bytes | `{uploadId,expiresAt}`; expiry is epoch milliseconds. |
| `POST /v1/jobs` | `{clientTurnId,sessionId,profileKind,history,input,uploadIds}` | Job descriptor directly. Same user + `clientTurnId` returns the original descriptor only when the HMAC-protected payload fingerprint matches. |
| `GET /v1/jobs/{id}` | — | Job descriptor directly. |
| `GET /v1/jobs/{id}/events?afterSequence=N` | — | Replayable SSE, ordered `seq > N`; `Last-Event-ID` is accepted equivalently. |
| `POST /v1/jobs/{id}/ack` | `{lastSequence}` | `204` only for the final sequence of a terminal job. |
| `POST /v1/jobs/{id}/cancel` | — | Job descriptor directly; exactly one `terminal/cancelled` event is appended. |

`safeProfile` contains only `kind`, `baseUrl`, `modelId`, `displayName`,
`effort`, `revision`, and `keyConfigured`. It never includes a key, a mask, or
a key length. A job descriptor is `{id,state,lastSequence,profileRevision,
terminalStatus?}`.

SSE records use `id: <seq>`, `event: <type>`, and a full normalized JSON event.
The only events are:

```text
{seq,type:"phase",phase:"preparing"|"reasoning"|"searching"|"generating"}
{seq,type:"reasoning_summary_delta",delta}  // legacy replay compatibility; new workers do not emit it
{seq,type:"text_delta",delta}
{seq,type:"tool_activity",kind:"webSearch",status:"started"|"completed"|"failed",displayText}
{seq,type:"sources",sources:[{title,url}]}
{seq,type:"terminal",status:"completed"|"failed"|"cancelled",inputTokens?,outputTokens?,totalTokens?,code?,retryable?}
```

The worker never requests, stores, relays, or logs raw hidden reasoning. A
provider reasoning field is reduced to the `reasoning` phase only; user-visible
detail comes from bounded normalized tool activities and never from hidden
chain-of-thought. A provider with no compatible activity emits only phases and
answer events.

## Operational controls

- PostgreSQL is authoritative. The migration runner uses an advisory lock;
  deploy it before API/worker processes.
- A worker claims only queued jobs with `FOR UPDATE SKIP LOCKED`, heartbeats a
  short lease, and records every event and sequence in one transaction.
  A recovered lease whose upstream-start marker was never written returns to
  the queue. Once that marker exists, this provider-agnostic service cannot
  resume an interrupted Responses SSE socket or query a response status with
  `store: false`; a new worker therefore must not claim or regenerate it. The
  job stays in a non-terminal observation hold until the configured server
  execution deadline, then receives a safe `job_timeout` terminal event. This
  is deliberately a no-duplicate-charge policy, not a claim that a worker
  restart can recover a successful upstream answer. Providers with a durable,
  idempotent response-status/retrieve API need an explicit future adapter
  before that limitation can be relaxed.
- The worker sends `Idempotency-Key: <relay job id>` upstream but still never
  retries after any text or summary event. Upstream failures become one safe
  terminal category with no response body retained.
- API acknowledgement marks completed delivery data for prompt reaping. The
  reaper terminalizes and removes every expired job (including stale queued or
  running rows) and removes acknowledged terminal jobs. It places encrypted
  upload paths in a transactional cleanup queue before deleting database rows;
  post-commit unlink succeeds before the queue record is removed, with bounded
  retry after a crash or filesystem failure. Unbound uploads have a shorter
  expiry.
- Custom provider URLs must be HTTPS, exact-allowlisted hostnames, no embedded
  credentials/query/fragment/non-443 port, and DNS-resolve exclusively to
  public addresses. Every upstream request repeats validation, connects to the
  vetted address, preserves TLS hostname verification, and refuses redirects.
  Production additionally needs an egress firewall that permits only the
  approved public HTTPS path and no service/private networks.
- A deployment may designate an exact subset of already-allowlisted,
  operator-owned provider hosts as trusted internal hosts. Compose maps only
  those names to the Docker host gateway and egress accepts only one
  `172.16.0.1` through `172.31.255.1` bridge-gateway address; this is a narrow
  same-host HTTPS route, never a bypass for arbitrary private/LAN/metadata
  origins.
- TLS terminates at a trusted HTTPS reverse proxy. Do not expose the API
  directly to the public internet, mount the upload volume publicly, or enable
  proxy-derived request identity without proxy network controls.
- Back up PostgreSQL and the upload volume only into encrypted storage. Test
  restore/migration forward paths before enabling registration. Rotate
  `RELAY_MASTER_KEYS` by adding a new highest version and running the profile
  key-rotation operation in a controlled deployment.

Safe telemetry is limited to event category, safe code, model kind, status,
duration, and aggregate byte/count values. Do not add raw `Error` objects,
headers, URLs, prompts, event frames, image data, keys, tokens, or provider
error bodies to logs.

## Verification

```powershell
Set-Location relay
npm run lint
npm run typecheck
npm test
npm run test:integration
npm run test:runtime
npm run build
npm audit --omit=dev
```

The included integration contract tests are database-free. Before a release,
run the same API/worker flow against a disposable local PostgreSQL instance
and mock HTTPS upstream: register, profile validation, upload, duplicate job
submission, partial SSE disconnect/replay, cancellation, terminal ack, and
reaper deletion. Production device lifecycle validation remains owned by the
HarmonyOS client release gate.

`npm run test:integration` starts a throwaway PostgreSQL 16 Docker container
when the Docker daemon is available, then removes it. If the daemon is absent,
the command runs only the database-free contract suite and reports the
PostgreSQL cases as skipped; that is not equivalent to a passed database gate.
