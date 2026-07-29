# Relay Delivery, Authentication, and Recovery

> Executable contract for the durable server relay and its HarmonyOS client boundary.

## 1. Scope / Trigger

- **Trigger:** changing relay authentication, profile save, upload/job/replay/ack transport, local relay metadata, lifecycle recovery, deployment ingress wiring, or the relay's pinned upstream DNS connection.
- **Scope:** `relay/`, `domain/relay/`, `domain/ports/ChatPorts.ets`, `infrastructure/network/Relay*.ets`, `application/chat/ChatOrchestrator.ets`, `ApplicationContainer`, `EntryAbility`, and the relay/persistence/orchestrator contract suites.
- The relay owns upstream execution and ephemeral delivery data. The mobile client owns only local chat history, opaque refresh credentials, opaque job/upload ids, a replay cursor, and typed safe progress. It must never use the legacy direct Responses transport as fallback.

## 2. Signatures

```ts
interface RelayChatPort {
  uploadImage(image: RequestImageData): Promise<RelayUpload>;
  createJob(input: RelayJobCreateInput): Promise<RelayJobDescriptor>;
  replay(jobId: string, afterSequence: number, observer: RelayEventObserver): Promise<RelaySubscription>;
  acknowledge(jobId: string, lastSequence: number): Promise<void>;
  cancel(jobId: string): Promise<RelayJobDescriptor>;
}

interface RelayClientConfigurationPort {
  relayBaseUrl(): string | undefined;
  isConfigured(): boolean;
}

class UpstreamEgress {
  protected request(target: VettedOrigin, url: URL, apiKey: string, body?: string, signal?: AbortSignal, idempotencyKey?: string): Promise<EgressResponse>;
}

type CreateJobInput = {
  clientTurnId: string; // 1..128 chars, [A-Za-z0-9_-], stable only within its user
  profileKind: ModelKind;
  history: HistoryItem[];
  input: string;
  uploadIds: string[];
};
```

`RelayClientConfiguration` receives a deployment-injected HTTPS ingress. `ApplicationContainer` accepts it at the composition root and `EntryAbility` receives the generated build projection. `scripts/build.ps1 -RelayIngress 'https://...'` generates the ignored projection for that one build, then restores it to `undefined` in `finally`. There is no `relay.invalid` default, Settings field, Preferences key, or environment-variable fallback in the client.

## 3. Contracts

- Registration/login persist only an opaque refresh credential through `RefreshCredentialVaultPort`. `RelayNetworkAdapter.authorization()` refreshes an access credential for each ordinary authorized request and does not retain it as adapter state. A finite replay subscription may hold its own access credential only until close; it refreshes before `accessTokenExpiresAt - 30s` so a long-running job does not degrade permanently when its first token expires.
- An unavailable injected ingress produces `relay_unconfigured`; a saved refresh credential plus temporary refresh/network failure produces signed-in/offline bootstrap state. Only an explicit authentication rejection clears the refresh credential.
- Profile responses expose only `kind`, Base URL, model id/display/effort, revision, and `keyConfigured`. A profile replacement key is request-only and omitted when empty. Settings submits only a previously configured profile or one with a new non-empty key, so either model can be configured independently.
- Before `createJob`, persist a local user/assistant pair and a stable `clientTurnId`; persist upload ids before sending the create. A retry/cold start reuses both. The relay enforces per-user idempotency for the client turn.
- `RelayEventDecoder` accepts only normalized phase, legacy bounded reasoning-summary compatibility events, text, tool/source, usage, and terminal events. The current worker reduces provider reasoning-summary frames to the `reasoning` phase and never persists their text. Preserve allowed text-delta whitespace; never retain raw upstream frames or hidden reasoning. Terminal errors map only to safe `AppError` kinds/codes and honor an explicit relay `retryable` flag.
- `response.completed` is the authoritative provider terminal. For the compatible subset that ends with an explicit `response.output_text.done` followed by `[DONE]`, the worker may emit one completed terminal after the stream ends; a bare `[DONE]` or text delta never proves completion.
- The worker lease monitor is an ownership/cancellation guard, not an upstream-health probe. A transient rejection from `heartbeat()` or `cancellationRequested()` emits one safe `job_monitor_failed` aggregate but must leave an already-open upstream stream running; only an explicit cancellation result or a confirmed false lease result may abort that stream. The final `job_terminal` aggregate includes only `terminalStatus`, safe error `code`, `eventCount`, and the last normalized event type; it never contains a provider frame, URL, header, credential, prompt, or answer text.
- `applyRelayEvent()` transactionally advances only the expected sequence with local content/summary/terminal state. Duplicate is a no-op; gap causes replay. ACK only after the terminal transaction commits; a failed ACK remains recoverable until relay acknowledgement/expiry.
- API-24 relay replay uses authenticated `GET /events?afterSequence=<cursor>&once=1` batches with `text/plain` SSE framing. The adapter decodes that complete body only through `Utf8SseDecoder`, advances its temporary polling cursor, and stops only on a normalized terminal event. A local `applyRelayEvent()` failure closes the subscription but leaves the assistant status and durable cursor unchanged for foreground/network replay; it must not locally fail/ACK the server job.
- Background closes only the local subscription. Foreground and `netAvailable` resume the active binding first, then run serialized cold recovery for inactive bound jobs, unbound submits, and unacknowledged terminal jobs. `ohos.permission.GET_NETWORK_INFO` is required for the narrow network observer; foreground recovery remains the safe fallback when observation cannot register.
- A first user Stop persists `cancel_requested`, commits the local `cancelled` assistant row, and returns control before awaiting `POST /cancel`. The network cancel runs afterward; durable recovery retries it without allowing that job to revive the local assistant.
- `RELAY_TRUSTED_INTERNAL_PROVIDER_HOSTS` is optional and must be an exact subset of `RELAY_ALLOWED_PROVIDER_HOSTS`. It permits only the operator-provisioned Docker host-gateway address (`172.16/12` with final octet `1`) for that fixed hostname; all user-configured origins still require public-DNS egress validation.
- `UpstreamEgress` pins every outbound connection to the previously vetted `VettedOrigin.address`; it must not call the system resolver again. Undici requests Node lookup with `options.all === true`, so the lookup callback must return `[target.address]` in that form and the ordinary `(address, family)` pair otherwise. Returning the ordinary pair for `all: true` produces an invalid-address connection failure before upstream authentication.
- `POST /v1/jobs` receives only the client's opaque, stable `clientTurnId`; its local conversation id is not an authorization/session value. The API derives the persisted `relay_jobs.session_id` exclusively from `SessionService.authenticate()`. A bounded legacy `sessionId` field may be accepted during staged local upgrades but is ignored. This keeps idempotent recovery compatible with existing local rows while preventing a client from selecting another relay session.

## 4. Validation & Error Matrix

| Condition | Boundary result | Required behavior |
| --- | --- | --- |
| Missing/invalid ingress | `networkUnavailable/relay_unconfigured` | Do not contact a placeholder or user-supplied endpoint. |
| Saved refresh + temporary outage | `{ signedIn: true, offline: true }` | Keep bootstrap ready and retry on lifecycle recovery. |
| Refresh 401/403/session revocation | signed out | Clear only local usable refresh credential; keep local chats. |
| HTTP 429, timeout, 5xx | safe rate/timeout/network error | Preserve typed retryability; never expose response body. |
| Duplicate relay sequence | duplicate outcome | Do not append text/summary or re-finalize. |
| Sequence gap | gap outcome | Close/replay after durable cursor; do not guess missing text. |
| Background/network loss | offline delivery state | Do not cancel/interrupt server job; resume same binding. |
| Terminal before successful ACK | unacknowledged terminal binding | Retry ACK on cold/foreground/network recovery. |
| Access token reaches its refresh margin during a live finite replay | refresh credential exchange | Continue from the same cursor with the replacement token; never loop forever on an expired initial token. |
| Local event transaction fails | unchanged local cursor and streaming relay row | Close the local subscription; recover/replay the same event later without a terminal transition or ACK. |
| One lease-monitor database query rejects transiently | safe `job_monitor_failed` aggregate | Continue the open upstream stream; a subsequent successful heartbeat remains authoritative. |
| Monitor returns explicit cancellation or false lease | local upstream abort / recovery ownership path | Stop observation without fabricating a second terminal event. |
| Pinned lookup with `all: true` | one vetted address record | Return `[target.address]`; never return a string/family pair or perform a new DNS lookup. |
| Job create has a local conversation id or omitted legacy field | authenticated relay session | Ignore that client field and persist the session id from the validated bearer token. |
| Client turn id has whitespace, controls, or unsupported characters | `bad_request` | Reject before encryption or a job insert; do not treat a deterministic contract error as an upstream outage. |

## 5. Good / Base / Bad Cases

- **Good:** a configured build injects `https://relay.example.test`; each job request obtains a fresh access credential, and only the rotated opaque refresh value reaches secure storage.
- **Good:** an image create response is lost after upload. Recovery reads the stored upload id and original client turn id, performs one idempotent create, then replays from sequence zero.
- **Base:** a signed-in device is offline at startup. It enters ready/offline rather than onboarding and later resumes recovery.
- **Good:** an allowlisted upstream resolves to several public addresses; the profile test connects through the chosen vetted address, including when Undici requests all records.
- **Good:** an app restarts with its existing base36 local turn key; the same key recreates or returns only its user-scoped relay job, while the job stores the bearer-token session id.
- **Good:** a response outlives its initial access token. The finite poll refreshes before expiry, retains no token after `close()`, and requests the next `once=1` page with the same durable cursor.
- **Bad:** use `AppPreferences`, Settings, or a local model Base URL as relay ingress. This permits user-controlled server routing and breaks the deployment boundary.
- **Bad:** ACK on receipt of a terminal event before committing the local terminal row, or cancel because the app backgrounded. Either loses a completed answer.
- **Bad:** respond to an Undici `all: true` lookup with `callback(null, target.address.address, target.address.family)`. Node interprets that response as a record list and the request fails before it reaches the provider.
- **Bad:** require local chat/session identifiers to be UUID relay-session identifiers, or persist a user-supplied job-session field. Local chat identity and authenticated relay session ownership are separate boundaries.
- **Bad:** convert a local RDB write failure while applying sequence `n` into a failed assistant row. That prevents replay from applying `n` after storage recovers and can incorrectly acknowledge the only server copy.

## 6. Tests Required

- `InfrastructureContractCases.ets`: no ingress fallback, strict HTTPS/port normalization, configured injection, finite `once=1` decoding/CA injection, expiring replay-token refresh, unconfigured no-contact behavior, and safe terminal error/retryability mapping.
- `ConfigurationContractCases.ets`: Sol-only and Terra-only profile save submits only the intended profile.
- `PersistenceContractCases.ets`: v0-v5 additive migration, relay metadata without credentials, transactional event cursor, upload ids, and acknowledgement marker.
- `ChatOrchestratorContractCases.ets`: unbound idempotent recovery, duplicate/gap behavior, local event-transaction failure retaining the replay cursor, background/foreground and active `netAvailable` replay, terminal ACK retry, and upload reuse after create-response loss.
- `relay/test/unit/egress.test.ts`: start a local fixture server, make `UpstreamEgress` resolve a non-routable hostname to its fixed address, and assert the actual Undici request receives the fixture response. This must exercise the `options.all === true` lookup shape rather than only testing origin validation.
- `relay/test/unit/worker-service.test.ts`: hold a fixture SSE open past 60 seconds, reject its first lease-monitor query, and assert the `AbortSignal` remains live before a later normal terminal; assert monitor/terminal diagnostics retain only safe aggregate fields.
- `relay/test/integration/postgres-relay.test.ts`: submit an API job with a bounded local conversation id and assert the stored `session_id` equals the authenticated session id, while `client_turn_id` retains the opaque local id; assert an owner-authenticated `once=1` page emits ordered SSE framing as `text/plain` with `no-store`.
- `relay`: `npm run lint`, `npm run typecheck`, `npm test`, and `npm run test:integration`; report Docker-dependent PostgreSQL cases as skipped when the daemon is unavailable.
- Run `./scripts/build.ps1 -Task domainTests` and `./scripts/build.ps1 -Task all`. For device release, verify `netAvailable` and foreground fallback on the target API level.

## 7. Wrong vs Correct

### Wrong

```ts
// A volatile access value is kept for the adapter lifetime, and a background
// transition changes a durable server job into a local interruption.
this.access = refreshed.accessToken;
await this.finishRun(run, 'interrupted', backgroundError, false);
```

### Correct

```ts
// Refresh for the one request, retain only the opaque refresh credential, and
// resume the active binding before the serialized inactive-job recovery scan.
const authorization = await this.authorization();
return this.gateway.request(method, this.url(path), authorization, body);

await this.resumeActiveRelayRun();
await this.recoverRelayJobs();
```

### Wrong

```ts
lookup: (_hostname, _options, callback) => callback(null, target.address.address, target.address.family)
```

### Correct

```ts
lookup: (_hostname, options, callback) => {
  if (options.all === true) {
    callback(null, [target.address]);
    return;
  }
  callback(null, target.address.address, target.address.family);
}
```

### Wrong

```ts
jobs.create(identity.userId, input); // trusts input.sessionId from the device
```

### Correct

```ts
const identity = await sessions.authenticate(request.headers.authorization);
const job = await jobs.create(identity.userId, identity.sessionId, input);
```
