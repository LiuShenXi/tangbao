# Durable relay and recoverable chat design

## Decision summary

Introduce a new `relay/` TypeScript service with two independently runnable
roles: an HTTP API and a durable job worker. PostgreSQL is the source of truth
for authentication, profiles, jobs, event cursors, and worker leases. This
does not require a separate queue product in the first release: workers claim
jobs with transactional leases and `FOR UPDATE SKIP LOCKED`.

The HarmonyOS client no longer opens a Responses SSE connection to a user
endpoint. It creates a server-owned job, persists the job id and replay cursor
locally, then consumes the relay's normalized event feed. The relay worker,
not the device, owns the upstream Responses-compatible SSE connection.

This is deliberately a delivery service, not a cloud history product. A job
contains the minimum encrypted request snapshot and normalized output required
to finish and replay one turn. The records are deleted after a terminal answer
is durably acknowledged by the client or at a seven-day maximum retention
deadline.

## Boundaries and ownership

| Boundary | Owns | Must not own |
| --- | --- | --- |
| HarmonyOS client | local conversation history, current draft, user-visible render state, encrypted login session, per-job replay cursor | API keys after profile save, raw upstream SSE, server worker lifetime |
| Relay API | registration/login, safe profile metadata, idempotent job creation, authenticated replay/ack/cancel APIs | long-running upstream stream, plaintext key responses, chat-history browsing |
| Relay worker | durable job lease, upstream Responses request, provider decoding, normalized event append, terminal transition | client lifecycle, raw reasoning persistence, automatic duplicate generation after visible output |
| PostgreSQL + encrypted upload volume | session hashes, encrypted model keys, encrypted ephemeral request/event/result data, job/event ordering | plaintext key/password, raw SSE/provider error body, permanent conversations |
| Existing local RDB | new relay job binding/cursor and the recovered assistant answer/summary | API keys, bearer tokens, raw provider payloads |

The first relay release deliberately does **not** migrate local Asset Store
keys, existing local provider configuration, or local conversations to the
server. An upgraded app enters the account flow and reads only server-managed
profiles after authentication. Existing data is neither uploaded nor used to
seed a relay profile. Any local database schema change is only an additive
implementation detail for records created by the new release; it is not a
legacy-account migration.

## Server shape

### Processes and deployment

`relay/` will contain a TypeScript workspace with the following entry points:

- `api`: authenticated REST endpoints plus a replayable SSE endpoint.
- `worker`: leases queued/running jobs, streams the selected upstream, and
  records normalized events.
- `migrate`: applies PostgreSQL migrations before the API/worker start.
- `reaper`: may run in the worker process; removes acknowledged or expired
  delivery content and abandoned temporary uploads.

The first deployment is one container image run as separate API and worker
services, one PostgreSQL instance, and a persistent non-public volume for
temporary encrypted image uploads. TLS terminates at the deployment's trusted
reverse proxy; the relay itself accepts authenticated requests only over the
configured HTTPS ingress. PostgreSQL backups and the upload volume must use
encrypted storage. Runtime secrets are deployment inputs, never repository
configuration or client settings.

The worker's maximum execution time is a server policy (`RELAY_JOB_MAX_MS`),
with a first-release default of 30 minutes. It is independent of the current
device's 300-second read timeout. A provider terminal event wins over this
guard; a guard expiry writes one safe, retryable terminal failure. A worker
restart releases a short lease and another worker resumes observation of the
same job; it never starts a second upstream generation for a job that may
already have emitted output.

### Authentication and sessions

`POST /v1/auth/register` accepts an email address and password, normalizes the
email, applies IP/account rate limits, hashes the password with Argon2id, and
returns a newly created session. Registration is therefore login; no email
verification, message delivery, password reset, or SMS path is implemented in
this release.

`POST /v1/auth/login`, `POST /v1/auth/refresh`, and `DELETE /v1/auth/session`
complete the ordinary session lifecycle. The server keeps a hash of each
opaque refresh token, a device/session id, rotation and revocation metadata,
and a last-used timestamp. The mobile client stores the refresh credential in
the platform secure store and refreshes short-lived access tokens silently on
resume/startup. It stays signed in through locks and restarts until explicit
sign-out or server revocation; a failed refresh is the only condition that
returns it to sign-in.

Password, refresh, access, authorization, and upstream-key values are never
logged, returned in a diagnostic response, placed in AppStorage/RDB, or
included in a test fixture. Authentication errors are reduced to fixed safe
categories.

### Server-managed model profiles

Profiles are keyed by `(user_id, model_kind)` for the existing `terra` and
`sol` selection model. Their safe projection contains `baseUrl`, `modelId`,
`displayName`, `effort`, a monotonically increasing `revision`, and
`keyConfigured`. It never contains a key or its length/mask.

`PUT /v1/model-profiles/{kind}` receives the reusable Settings-page fields
and an optional `apiKey`:

- an omitted key retains the already configured server key;
- a non-empty key atomically replaces it only after profile validation;
- `DELETE /v1/model-profiles/{kind}` removes both profile and encrypted key.

The endpoint performs the server-side equivalent of the current connection
test, returns only a safe status/profile projection, and persists no key when
validation fails. A request-local proposed key is cleared after that request.
The client consequently sends a key only during create/replace/delete actions
and can retain only the non-secret profile projection.

Profile keys use versioned AES-256-GCM envelope encryption. Ciphertext,
nonce, authentication tag, and key version are stored separately; the active
key-encryption key is injected from the deployment secret manager. A rotation
job re-encrypts rows without returning any plaintext key. Passwords use their
own Argon2id hash and are never encrypted/decrypted as credentials.

### Safe upstream egress

A user-entered Base URL is a server-side egress target and receives all of the
following checks before validation or a worker request:

1. Normalize a HTTPS origin/path with no embedded credentials, fragment, or
   ambiguous encoding. Reject control characters and unsupported ports.
2. Require the profile origin to be in the relay's per-profile validated-host
   allowlist and, where configured, the deployment's provider-domain allowlist.
3. Resolve the hostname through the relay resolver and reject loopback,
   link-local, RFC1918, carrier-grade NAT, multicast, documentation, IPv6
   local/unique-local, metadata, and all other non-public addresses.
4. Connect using the vetted resolved address while retaining the original host
   for TLS SNI/hostname verification; revalidate on every new connection to
   prevent DNS rebinding.
5. Disable redirects (including HTTP-to-HTTPS redirects); each requested
   origin/path is validated directly. Egress firewall rules allow only the
   approved public HTTPS route and no internal service network.

The HTTP client has bounded connect/header/body sizes and no inherited proxy
environment variables. Provider responses and error bodies are parsed only at
the narrow decoder boundary, then discarded after producing a safe event or
error category.

## Durable job and event protocol

### Server persistence

The server schema uses opaque UUIDs and indexed ownership fields; user text is
not part of an index or log field.

| Table | Key fields and responsibility |
| --- | --- |
| `users` | id, normalized unique email, Argon2id password hash, timestamps, disabled state |
| `sessions` | user id, hashed opaque refresh token, rotation/revocation/expiry metadata |
| `model_profiles` | user/kind unique key, safe metadata/revision, key ciphertext/nonce/tag/version |
| `relay_jobs` | id, user/profile/revision, unique `(user_id, client_turn_id)`, encrypted minimal request snapshot, state, lease, terminal/expiry/ack metadata |
| `relay_job_events` | `(job_id, seq)` unique, normalized event type, encrypted bounded payload, created timestamp |
| `relay_uploads` | job id, encrypted non-public file path, mime/size/hash/expiry metadata; no public URL |

Every job event is appended in the same transaction that advances the job's
last sequence or terminal state. Events are immutable and have strictly
increasing positive `seq` values per job. An event payload may contain only
one of the bounded public contract forms below. The relay never stores raw SSE
frames, raw provider errors, raw hidden reasoning, or arbitrary tool payloads.

The job request snapshot contains the current user input, the selected safe
profile revision, the bounded completed-history projection, and opaque upload
ids needed for the worker to reproduce the one upstream call after a worker
restart. It is encrypted at rest and deleted together with the job. Images are
uploaded before job creation to a non-public encrypted temporary volume; the
worker creates the upstream data representation in memory only and clears it
after dispatch. This preserves existing current-turn image support without
putting data URLs in the client RDB or server logs.

### Public API contract

All job/profile routes require a valid access token and enforce user ownership
in the SQL predicate. Responses send safe structured fields only.

| Endpoint | Contract |
| --- | --- |
| `POST /v1/uploads` | Authenticated, bounded current-turn image upload; returns opaque upload id. The object expires unless referenced by a newly created job. |
| `POST /v1/jobs` | `{ clientTurnId, sessionId, profileKind, history, input, uploadIds }`; atomically inserts/returns the same job for the same user/client turn. A different payload with a reused id returns safe `409`, never a second generation. |
| `GET /v1/jobs/{id}` | Returns owner-scoped job state, last sequence, terminal metadata, and safe profile revision; it is a recovery snapshot, not history browsing. |
| `GET /v1/jobs/{id}/events?afterSequence=N` | Sends all events with `seq > N` in order as SSE, then waits for new events until terminal/disconnect. Supports `Last-Event-ID` equivalently and emits safe heartbeat comments. |
| `POST /v1/jobs/{id}/ack` | Accepts a terminal `lastSequence` only after the client has durably saved it locally; marks content eligible for prompt deletion. It is idempotent. |
| `POST /v1/jobs/{id}/cancel` | User-initiated cancellation only. Marks cancellation requested, aborts the worker request when owned, and appends one `terminal.cancelled` event. |

`POST /v1/jobs` is the acknowledgement boundary. The client may say a turn is
submitted only after it receives/persists the job descriptor. If it dies before
that response, it retries the same locally persisted `clientTurnId`; the relay
returns the existing job if creation had already succeeded. A locally queued
turn that never reached the relay needs a later app launch/network connection
to be submitted; no mobile process can guarantee delivery after it has been
force-stopped before contacting any server.

### Normalized events

```ts
type RelayEvent =
  | { seq: number; type: 'phase'; phase: 'preparing' | 'reasoning' | 'searching' | 'generating' }
  | { seq: number; type: 'reasoning_summary_delta'; delta: string }
  | { seq: number; type: 'text_delta'; delta: string }
  | { seq: number; type: 'tool_activity'; activity: SafeToolActivity }
  | { seq: number; type: 'sources'; sources: Array<SafeSearchSource> }
  | { seq: number; type: 'terminal'; status: 'completed' | 'failed' | 'cancelled'; usage?: SafeUsage; error?: SafeRelayError };
```

The provider decoder maps only explicit, provider-safe reasoning-summary
fields to `reasoning_summary_delta`. It neither requests nor falls back to raw
reasoning content. A provider with no safe summary emits phases and ordinary
answer events only. Server and client limit event size, summary length, source
counts, and total replay size; a malformed/provider-unknown event is ignored
or becomes one safe terminal failure without echoing the payload.

A worker never retries a generation after it has appended a visible text or
summary event, because that could duplicate output and cost. Before visible
output, it may make one explicitly classified transient retry under the same
job/lease policy; otherwise it writes a terminal safe failure. Duplicate
workers cannot own a valid lease simultaneously, and terminal transitions are
conditional on the current non-terminal state.

## Client state and recovery design

### Domain ports and persistence

Replace the direct `ResponsesNetworkPort` path with a typed `RelayChatPort`.
The port encapsulates session refresh, uploads, idempotent job submission,
event replay, snapshot lookup, acknowledgement, and explicit cancel. Pages and
repositories receive no relay JSON, access token, provider payload, or key.

Add a local RDB schema revision with additive tables/columns for:

- a durable local `client_turn_id` and selected profile revision on the
  assistant placeholder;
- a `relay_jobs` binding from local assistant message to server job id, state,
  and `last_applied_seq`;
- bounded safe reasoning-summary segments/projected final summary per assistant
  message.

The repository exposes one transactional `applyRelayEvents()` operation. For
the next expected sequence only, it appends text/summary, updates safe sources
or activities, writes the local replay cursor, and finalizes the assistant
row if the event is terminal. A duplicate sequence is a no-op; a gap is not
applied and triggers snapshot/replay from the stored cursor. The terminal
cursor and local message state commit together before the client calls `ack`.
This makes replay idempotent through an app kill between network receipt and
local persistence.

### Lifecycle state machine

```text
local draft
  -> local placeholder + persisted clientTurnId (submitting)
  -> server job bound (queued)
  -> replaying phases/text/summary (active)
  -> terminal persisted locally (completed | failed | cancelled)
  -> acknowledgement accepted -> relay delivery data removed

background / network loss / process death: retain submitting|queued|active
  -> start, foreground, or network-restored recovery scans bindings
  -> retry idempotent submit if jobId is absent; otherwise replay after cursor
```

`EntryAbility.onBackground()` no longer marks an answer interrupted or cancels
the server job. It checkpoints already applied state and may end the local SSE
subscription. `onForeground()`, app cold start, and network restoration run a
single serialized recovery coordinator. The coordinator refreshes a session if
needed, submits any locally durable `submitting` turn with its same idempotency
key, queries each non-terminal job, and replays all missing events. Existing
startup code must stop converting a relay-bound active message into
`interrupted`; only an explicit relay terminal event decides its final status.

The one-active-run UI rule remains: while a local session has an active relay
job, send/selection/session mutation controls stay gated. A user pressing Stop
is the only path that sends `cancel`; losing focus, locking, switching screens,
or a socket timeout never means cancellation. A short platform background task
may improve live delivery but is optional; correctness depends solely on the
server event log and cursor replay.

### Reasoning summary and progress UI

Keep transport health distinct from model work phase. `ChatViewState` gains a
safe reasoning-summary projection and a recovery/connection status derived
from the relay binding. `ChatPage` receives a focused status component rather
than provider events.

- During `preparing`, `reasoning`, `searching`, or `generating`, show the
  user-safe Chinese phase label and a three-dot animation.
- The three dots are three bounded ArkUI shapes with a staggered opacity/scale
  animation, not text glyphs; reduced-motion mode renders the same label and
  static dots.
- A `reasoning_summary_delta` becomes a distinct collapsible “思考摘要” region
  on the active/terminal assistant message. It contains only approved summary
  text and does not call it, or imply it is, hidden chain-of-thought.
- If live delivery drops, keep the phase/status truthful (for example,
  “正在恢复连接，回答已在服务端继续生成”) rather than leaving a frozen
  “正在思考”. Once replay resumes, normal phases continue.
- Completed text is still rendered as lightweight text while active and parsed
  once as safe Markdown only after its local terminal transaction commits.

All status controls keep Chinese accessibility labels, 48vp interaction
targets where interactive, existing design tokens, and stable message identity
for last-row updates.

## Failure, retention, and operational policy

| Situation | Required result |
| --- | --- |
| Device locks/backgrounds/network drops after job creation | Worker continues; client reconnects from `last_applied_seq`; no cancel is issued. |
| Client dies after create request but before response | Same `clientTurnId` returns the existing job on next recovery. |
| Client applies event then dies before cursor commit | Event is replayed and transactionally de-duplicated. |
| Client commits terminal then dies before ack | Terminal remains replayable; a later idempotent ack deletes it. |
| Relay/worker restarts | Lease recovery resumes observation without duplicate upstream generation after visible output. |
| Upstream explicit failure/timeout | One safe terminal failure, no raw body, user gets typed retry guidance. |
| User cancels | One `cancelled` terminal event; worker stops; partial content is handled by existing terminal policy. |
| Session revoked | Relay denies events/jobs; client clears local usable tokens and prompts for login without deleting local chat. |
| Ack or expiry | Reaper deletes encrypted request/events/result/uploads. Unacknowledged terminal delivery data expires no later than seven days. |

Operational telemetry contains only bounded event type, safe error code,
HTTP status, duration, byte/count aggregates, job state, and model kind. It
must not include user/assistant text, email, endpoint URL, headers, API key,
token, raw SSE/provider body, stack trace, or image contents. Alert on queue
age, lease recovery, failure categories, reaper lag, and replay gap rate.

## Rollout and rollback

1. Deploy and health-check the relay privately with empty user/profile/job
   tables and migration backups. Do not import any old client data.
2. Release a client build that requires relay authentication before chat and
   uses server profiles. The direct local-key transport is removed from the
   active code path, not silently used as fallback.
3. Enable registration only after API/worker/reaper health, encryption-key
   availability, egress policy, and database backups are verified.
4. Monitor only aggregate safe operational metrics during a staged rollout.

Rollback before enabling registration is a deployment rollback plus migration
forward-fix (never schema/data deletion). After users create relay jobs, do
not redirect them back to direct upstream streaming: it would break delivery
and credential guarantees. Instead keep the relay available, disable new
registration/profile changes if required, and ship a forward client/server
fix. The relay's seven-day expiry is not a substitute for incident recovery.
