# Implementation plan: reliable streamed replies and reasoning summaries

## Preconditions and implementation gates

- This is a complex, cross-service change. Do not start code changes until the
  user reviews the final planning artifacts and the Trellis task is activated.
- Treat `relay/` as a new service. Do not put server secrets, production URLs,
  credentials, or deployment-specific values in the application repository.
- The existing direct client stream remains available only until the client
  cutover is complete; it is not a fallback after relay authentication has
  been enabled.
- No old local key/configuration/chat-data migration or upload is permitted.

## Ordered delivery plan

### 1. Establish relay foundations

1. Create `relay/` TypeScript workspace, pinned package manager metadata,
   lint/type/test commands, Docker image, API/worker/reaper entry points, and
   environment schema that rejects missing/weak encryption and session
   secrets at boot.
2. Add PostgreSQL migrations for users, hashed/revocable sessions,
   model profiles, jobs, immutable sequenced events, worker leases, and
   temporary uploads. Add indexes for user ownership, idempotency,
   recoverable job scans, queue claim, and retention reaping.
3. Implement a small transactional database layer with parameterized queries,
   migration locking, ownership predicates, conditional terminal transition,
   and `FOR UPDATE SKIP LOCKED` job claims. Include test containers or a
   disposable local PostgreSQL test fixture; never run tests against a shared
   developer/production database.
4. Add safe error and diagnostic facades. Test that non-safe values cannot be
   accepted by log/telemetry call sites.

**Gate:** a clean relay database can migrate, API/worker can start without
logging secrets, and all migration/lease/unit tests pass.

### 2. Implement account sessions and profile/key boundaries

1. Implement email/password register and login with Argon2id, normalization,
   rate limiting, generic account-enumeration-safe responses, opaque refresh
   tokens stored only as hashes, rotation, and explicit revocation/sign-out.
2. Implement access-token refresh and authenticated middleware that resolves a
   user before every profile/job query.
3. Implement profile safe projections and create/replace/delete semantics for
   `terra` and `sol`. Enforce one per user/model kind and a profile revision.
4. Implement versioned AES-256-GCM key encryption, server-side profile
   validation, request-local key clearing, and key-rotation support. Prove API
   responses, database error paths, and diagnostic capture never expose key
   material or masks/lengths.
5. Implement HTTPS origin normalization, public-address validation, vetted
   DNS connection binding, redirect denial, response limits, and outbound
   egress policy before validation and every worker call.

**Gate:** auth/profile integration tests cover registration-as-login, restart
session refresh, sign-out/revocation, key replacement/removal, malformed
profiles, DNS/private-IP/redirect SSRF attempts, and secret redaction.

### 3. Implement durable job execution and replay

1. Define the typed relay request/event/error schemas shared by API and worker.
   Bound every string, list, image, event, and replay page; reject unknown
   input rather than retaining raw JSON.
2. Implement encrypted temporary image upload and job creation. Persist a
   request snapshot plus a user-scoped unique `clientTurnId`; on duplicate,
   return the original job only if the stable payload fingerprint matches.
3. Implement the worker queue lease/heartbeat/cancellation loop. Create the
   upstream Responses request from server-owned profile/key and decode only
   allowed text, source, tool, phase, and safe reasoning-summary events.
4. Append every normalized event with a strictly increasing sequence in a
   transaction. Make terminal transitions idempotent and prevent a worker
   retry after any visible output. Implement server timeout and restart/lease
   behavior.
5. Implement owner-scoped job snapshot, `afterSequence` SSE replay with
   heartbeat, terminal acknowledgement, cancellation, and reaper deletion.
   Ack must delete/mark all request/event/result/upload delivery data only
   after the client declares its terminal cursor durable.

**Gate:** black-box API/worker tests prove duplicate create is one upstream
call; replay after arbitrary cursor is ordered; post-terminal reconnect works;
worker restart does not duplicate a visible response; cancellation produces one
terminal event; ack/TTL removes all delivery content; raw SSE/reasoning/error
markers are absent from storage and logs.

### 4. Refactor client authentication and configuration

1. Add typed relay API/auth/session ports and infrastructure adapters. Store
   only the encrypted refresh credential in the platform secure store; keep
   access tokens request-local and clear them after use.
2. Replace onboarding with register/login entry. Registration must immediately
   publish a signed-in bootstrap state; token refresh on launch/foreground is
   silent, while revocation returns to sign-in.
3. Change the existing settings projection and save/test flow to server model
   profiles. Retain Base URL, model id, display name, effort, and per-model
   password input UX, but submit API key text only to the replacement request.
   Safe snapshots report profile/key-configured state only.
4. Remove direct `ApiKeyVault` retrieval and direct upstream transport from the
   active chat path. Do not read, copy, or upload any legacy Asset Store key.
   Retain no hidden local-key fallback.
5. Add explicit account sign-out that revokes/clears the local usable session
   while leaving ordinary local conversation data intact unless the user
   separately chooses a chat-clear action.

**Gate:** configuration and security contract tests prove server profiles are
the only active request configuration, keys cannot appear in client snapshots,
and an old local key cannot be sent during onboarding/settings/chat.

### 5. Add client job state, replay, and lifecycle recovery

1. Add a local RDB schema revision and repository contracts for client turn
   id, relay job binding, profile revision, last applied sequence, and safe
   reasoning summary. Use an additive, transactional migration; do not
   transform/upload legacy rows.
2. Replace the streaming `ResponsesNetworkPort` use in `ChatOrchestrator` with
   typed relay submission/replay. Persist the local user turn and assistant
   placeholder with a `clientTurnId` before attempting create; bind the server
   job id transactionally when received.
3. Implement `applyRelayEvents()` with expected-sequence checks. Commit text,
   summary, sources/activities, terminal state, and cursor in one transaction;
   duplicate sequence is a no-op and gaps invoke replay rather than text
   concatenation.
4. Add one serialized recovery coordinator on startup, foreground, and network
   restoration. It replays relay-bound jobs and retries unbound local
   submissions with their original idempotency key. Backgrounding checkpoints
   but never sends cancellation or locally changes a relay job to interrupted.
5. Convert only a received terminal relay event into local completed/failed/
   cancelled state, then ack after the local terminal transaction commits.
   Update restart/stop semantics so Stop is the sole cancellation path.

**Gate:** contract and platform persistence tests cover process death at every
create/bind/apply/terminal/ack boundary, arbitrary replay offsets, gap repair,
background/lock/network transitions, single active run, idempotent terminal
state, and no duplicate server creation.

### 6. Implement safe reasoning summary and live status UI

1. Extend typed chat view/domain projections with bounded safe reasoning
   summary and relay-recovery state; no component parses relay/provider JSON.
2. Add a focused status component using design tokens and three staggered dot
   shapes. Animate only active model phases and render a static equivalent
   when reduced motion is set.
3. Add the collapsible “思考摘要” projection to the active/terminal assistant
   message. Render only relay-approved summary text, provide Chinese
   accessibility labels, and preserve the lightweight streaming/one-time final
   Markdown behavior.
4. Add a distinct reconnecting/delayed-delivery state so a lost subscription
   cannot look like a frozen “正在思考”. Keep composer/session action gating
   consistent with the active relay job.

**Gate:** UI/orchestrator tests prove animation-state/reduced-motion policy,
summary absence fallback, safe summary persistence/reopen, stable last-row
identity, no raw reasoning text, and correct connection-recovery copy.

### 7. Integrate, validate, and prepare deployment

1. Add local relay compose/dev instructions using placeholder values only;
document required deployment secret injection, migration backup, HTTPS ingress,
egress firewall, encrypted persistent volume, and monitoring categories.
2. Add end-to-end tests covering register → profile → job → stream → forced
   client disconnect → cold-start replay → local terminal save → ack cleanup.
   Run an equivalent upstream fixture that emits a safe summary and one that
   emits no summary.
3. Run the full HarmonyOS contract/build gates and install a clean app on the
   API-24 emulator. Smoke login, profile save, long-running replay, lock/
   background/kill/relaunch, network loss, cancellation, reduced motion, and
   `uitest dumpLayout`.
4. Before release, run physical nova 14 validation for login persistence,
   lock/background restoration, three-dot animation/reduced motion,
   accessibility order, image upload, and the existing chat/device scenarios.
5. Perform a release security audit: source/diff/log scans must contain no
   credential/token assignment, HTTP authorization body dump, provider raw
   frame/error, user content, image data URL, or legacy automatic-upload path.

## Required validation commands

Exact relay commands will be added with the workspace; the expected gate is:

```powershell
Set-Location relay
npm run lint
npm run typecheck
npm test
npm run test:integration

Set-Location ..
.\scripts\build.ps1 -Task domainTests
.\scripts\build.ps1 -Task all
.\scripts\Invoke-ReleaseSecurityScan.ps1
```

The client build and emulator smoke are required even when relay integration
tests pass. A node-only or mocked SSE test cannot validate HarmonyOS lifecycle
and RDB wiring.

## Risk ledger and rollback points

| Risk | Control | Rollback/forward action |
| --- | --- | --- |
| Duplicate/costly completion | Server idempotency key, job leases, no retry after visible event | Disable new creates if a defect is found; retain jobs and fix forward. |
| Key/prompt disclosure | Envelope encryption, safe schemas/log facade, security scan | Revoke affected sessions/profiles, rotate encryption key, investigate without logging content. |
| SSRF through custom Base URL | Origin/public-IP/DNS/redirect validation plus egress firewall | Disable profile saves/worker egress while rule is corrected. |
| Client loses terminal answer | Cursor and message update in one RDB transaction before ack | Do not ack until repair/replay confirms the terminal row. |
| Queue growth/abandoned jobs | Bounded request/events/uploads, ACK + seven-day reaper, metrics | Scale worker/reaper; never delete live jobs outside the documented expiry policy. |
| Release regression after real jobs exist | Staged registration and forward-compatible migrations | Keep relay path active; ship forward fix, not direct-stream fallback. |

## Definition of done

- Every PRD acceptance criterion has an automated or device-level validation
  result recorded against it.
- Relay migration, worker, security, API, client RDB, orchestrator, and UI
  contract suites pass from a clean environment.
- Emulator and physical-device checks demonstrate a completed answer after
  background, lock, network loss, force-stop/relaunch, and a response lasting
  beyond five minutes under the configured server policy.
- Reasoning UI contains only safe summaries/phases and the dot indicator
  respects reduced motion.
- Registration persists a login until sign-out/revocation; server profiles own
  all active keys; no legacy key/config/history migration code exists.
- Deployment runbook, incident/rollback boundaries, retention reaper, and
  secret/logging audit are reviewed before enabling real registration.
