# Stream delivery resilience research

## Repository findings

| Finding | Evidence | Planning implication |
| --- | --- | --- |
| The mobile transport has a 60-second connect timeout and 300-second read timeout. | `entry/src/main/ets/infrastructure/network/ResponsesStreamTransport.ets:14-15` | A direct device-to-upstream stream cannot support responses that legitimately exceed five minutes. |
| Backgrounding actively finalizes the run as `interrupted` and cancels its request. | `EntryAbility.ets:35-39`; `ChatOrchestrator.ets:557-569` | Removing this explicit cancellation is a necessary local improvement, but not a durable-delivery solution. |
| Startup marks unfinished local streams as interrupted. | `ApplicationContainer.ets:80-82`; `RelationalChatRepository.ets:276-284` | Local checkpointing preserves partial text only; it cannot recover future upstream bytes after a process death. |
| The existing network model has no job ID, replay cursor, reconnect endpoint, or server-owned worker. | `ChatPorts.ets:78-89`; repository root inspection | A new durable relay contract is required for no-loss delivery. |
| The decoder recognizes reasoning start but intentionally discards reasoning text. | `ResponsesEventDecoder.ets:23-25`, `118-144` | The UI feature must introduce a bounded, explicit summary event rather than expose raw provider payloads. |

## HarmonyOS platform boundary

The installed API 24 SDK exposes `BackgroundTasksKit` delayed suspend and
continuous-task APIs. Continuous work requires
`ohos.permission.KEEP_BACKGROUND_RUNNING`, a notification/WantAgent, and may
be cancelled by the system (including low-speed data-transfer cancellation).

Relevant SDK declarations:

- `C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\ets\api\@ohos.resourceschedule.backgroundTaskManager.d.ts`
- `C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\ets\api\@ohos.backgroundTaskManager.d.ts`

These APIs can improve short-lived background behavior and give the user a
visible ongoing-task notification. They cannot guarantee a process continues
after force-stop, device resource pressure, permission denial, or system
revocation. They are therefore a best-effort client enhancement, not the
source of delivery truth.

## Recommended delivery design

1. The client submits an idempotent create-job request and durably saves the
   returned `jobId` before waiting for stream events.
2. A server worker holds the upstream connection independently of client
   lifecycle. It appends normalized events to a durable per-job log with
   monotonically increasing sequence numbers.
3. The client subscribes with `afterSequence`; after reconnection or cold
   start it replays missing events and writes them idempotently to the local
   chat record.
4. The server exposes a terminal snapshot endpoint in addition to an SSE or
   WebSocket replay feed, so a completed result remains retrievable even if a
   live subscription fails.
5. Client background handling checkpoints its replay cursor and does not
   cancel the job. A platform background task may keep a short active
   subscription alive, but recovery never depends on it.

## Required safety boundaries

- Persist and replay only normalized user-visible events: safe reasoning
  summaries, text deltas, tool state, sources, and terminal status.
- Never persist raw SSE frames, raw provider error text, or private
  chain-of-thought.
- Use an idempotency key derived from the local user-turn identifier; repeated
  submissions must return the same job rather than start a second upstream
  completion.
- Server retry behavior must be explicit. Retrying an upstream generation
  after any visible token risks a duplicate answer and cost; the default is to
  preserve the failed terminal state unless the provider offers an idempotent
  resume mechanism.

## Confirmed credential boundary

The product uses BYOK. Registration immediately issues an authenticated user
session; clients retain that session securely until explicit sign-out or
server-side invalidation. Each supported model has one user-configured API
key. The client submits a key only on create/replace/remove; the relay stores
the value encrypted at rest and uses it only to make the selected user's
upstream request. Plaintext keys never appear in replay events, API responses,
logs, or ordinary client persistence.

## First-release authentication scope

Use email address plus password registration and issue the login session on
successful registration. Do not add email verification, password-reset mail,
or any outbound email integration in this task. The server still needs secure
password hashing and rate limiting; deferring email delivery must not imply
storing plaintext passwords or omitting abuse controls.

## Confirmed upstream-profile boundary

The client settings screen remains the user-facing configuration surface. It
submits Base URL, model identifiers, display names, reasoning effort, and one
per-model API key to the relay. The server owns the authoritative profile,
stores only the encrypted key, and uses the selected profile for durable jobs.
Because a user-supplied Base URL becomes a server-side outbound request target,
the relay must enforce HTTPS, allowed host policy, DNS rebinding and private-IP
checks, redirect validation, and egress limits before making any upstream call.

## Confirmed data-retention boundary

The relay is a durable delivery queue, not a cloud chat-history product. It
keeps only normalized live events and the final result long enough for a client
to replay and acknowledge delivery. The client then persists the terminal
answer to its existing local RDB history; the relay deletes its job content on
acknowledgment or retention expiry. No server-side historic-conversation view
is in scope. Completed but unacknowledged jobs have a maximum seven-day
retention period.

## Legacy migration decision

The current app has no production users. Do not implement migration from the
local Asset Store, local provider settings, or local chat database. The relay
release begins with a new registered account and empty server-side profiles,
which avoids any implicit local-key upload path.
