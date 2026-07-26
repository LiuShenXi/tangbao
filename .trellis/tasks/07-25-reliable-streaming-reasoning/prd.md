# Reliable streamed replies and reasoning summaries

## Goal

Make a submitted question reliably reach a terminal, viewable answer whenever
the upstream model completes successfully, including after the app is locked,
backgrounded, disconnected, or restarted. During a live response, show only a
provider-supplied, user-safe reasoning summary and a clear animated progress
indicator; never expose raw model chain-of-thought.

## Confirmed facts

- The client currently calls the Responses-compatible upstream directly with a
  local credential and a 300-second read timeout.
- Moving to the background explicitly cancels the active stream and records it
  as interrupted; app startup converts any remaining `streaming` rows to
  `interrupted`.
- The SSE decoder recognizes that reasoning has begun but deliberately drops
  reasoning text. The UI therefore shows a static `正在思考` state rather than
  a summary or animated activity indicator.
- There is no backend service in this repository. A device process cannot
  guarantee reception after the operating system suspends or kills it.

## Requirements

### R1 — Durable answer delivery

The system must create an idempotent server-side response job before the
client begins waiting for output. The server must continue receiving an
upstream model response when the client is offline, backgrounded, locked, or
terminated.

### R2 — Lossless reconnect and recovery

The client must persist the response job identity and its last applied event
sequence. On foreground, startup, or network restoration, it must reconnect
or fetch the job state and apply only missed events in order, without
duplicating text, tool activity, reasoning summaries, or terminal results.

### R3 — Bounded local resilience

For short background transitions where the process remains alive, the client
must checkpoint progress and avoid treating backgrounding itself as a user
cancellation. It must report recoverable connection issues without discarding
the server job.

### R4 — Safe reasoning summary

Show only an explicitly supplied, concise reasoning summary from the provider
or relay. Do not request, display, log, or persist raw hidden reasoning. When
the selected upstream cannot supply summaries, retain phase-level progress
feedback without fabricating a summary.

### R5 — Live progress feedback

Display a separate, accessible progress surface for preparing, reasoning,
searching, and response generation. The three-dot indicator must animate while
work is active and must fall back to a non-animated state when reduced motion
is requested.

### R6 — Correct terminal behavior

Timeouts, relay restarts, duplicate client submissions, upstream failure,
user-initiated cancellation, and client process death must result in one
unambiguous terminal state. A retry or reconnect must never create a duplicate
upstream request or charge-producing duplicate completion.

### R7 — Persistent user login

The client must authenticate each job and recovery request as a user. A valid
login session must remain available in secure local storage across app restarts
and device locks until the user explicitly signs out, the server revokes the
session, or the session is otherwise invalidated for security reasons.

### R8 — Per-model user API keys

Registration must create an authenticated session without a separate login
step. A user configures one upstream API key per supported model. The client
submits a key only when it is created, replaced, or explicitly removed; the
relay stores it encrypted and uses it server-side for that user's upstream
requests. The key must never be returned to the client, exposed in job events,
or written to logs.

### R9 — First-release email registration

The first release uses an email address and password. Successful registration
creates the authenticated session immediately. Email verification,
password-reset messages, and all other outbound email delivery are deferred to
a later release; their absence must not block registration or ordinary chat.

### R10 — Server-managed upstream profiles

Reuse the existing client settings experience for Base URL, model identifier,
display name, reasoning effort, and one API key per model. The client submits
these settings to the relay; the server validates and stores the upstream
profile and encrypted key for that user. The client retains only non-sensitive
display and selection state. User-provided Base URLs must be HTTPS and pass
server-side allowlist, DNS/IP, redirect, and outbound-network controls before
the relay ever contacts them.

### R11 — Ephemeral relay retention

The relay is a durable delivery queue, not a cloud chat-history product. It
retains only the normalized events and terminal result needed to deliver a
running job after client loss. The client writes the recovered terminal answer
to its existing local history. The relay must remove retained job content once
delivery is acknowledged or the configured retention deadline expires. The
maximum retention deadline is seven days.

### R12 — No legacy-key migration

There are no production users of the current local-only application. The first
relay release starts with newly registered users and does not migrate or upload
any legacy local API key, local configuration, or conversation data.

## Acceptance criteria

- [ ] A server job continues to a completed upstream result after the client
  app is backgrounded, locked, disconnected, or force-stopped; reopening the
  app renders the complete result without manual retry.
- [ ] A reconnect from an arbitrary event sequence resumes in order, produces
  no duplicated characters, and leaves exactly one completed assistant turn.
- [ ] A complex response that runs longer than five minutes is governed by the
  server job policy rather than the mobile client's fixed 300-second read
  timeout.
- [ ] A supported provider's reasoning summary appears incrementally in a
  distinct, collapsible presentation; raw reasoning is absent from the UI,
  local logs, telemetry, and persistence.
- [ ] Unsupported reasoning summaries degrade to animated phase status and
  complete answers still render normally.
- [ ] The progress indicator visibly animates during active work and is static
  when reduced motion is enabled.
- [ ] Automated tests cover backgrounding, cold-start recovery, temporary
  network loss, replay after a partial event stream, terminal de-duplication,
  cancellation, and a provider response without a reasoning summary.
- [ ] A signed-in user can close and reopen the app and recover only their own
  non-terminal or completed jobs without signing in again; explicit sign-out
  removes the locally usable session and prevents further job access.
- [ ] A user can independently configure, replace, and remove the key for each
  supported model. A relay job uses only the selected user's configured key,
  and no API key appears in an API response, client persistence record, event
  stream, diagnostic log, or error message.
- [ ] A new user can register with an email address and password and start
  using chat immediately without an outbound email service. Email verification
  and password-reset flows are explicitly unavailable rather than partially
  implemented.
- [ ] The existing settings screen can configure each user's Base URL, model
  identifier, display name, effort, and per-model key through the relay. The
  service never returns plaintext keys and rejects unsafe or disallowed Base
  URLs before any outbound model request.
- [ ] A completed relay job is recovered into the existing local chat history,
  then deleted from server-side delivery storage after acknowledgment or its
  retention deadline. The relay exposes no long-term cross-device chat-history
  view.
- [ ] A completed job that is not acknowledged remains replayable for up to
  seven days, then its event and result content is deleted by the relay.
- [ ] A clean install follows only the new registration and server-profile
  flows. No legacy local credential-migration code or hidden key upload exists.

## Out of scope

- A general-purpose multi-provider routing platform.
- Displaying private chain-of-thought or unbounded provider payloads.
- A broad visual redesign unrelated to the new progress and summary surfaces.

## Confirmed product decisions

- Registration immediately creates an authenticated login session; a separate
  phone-number/SMS login flow is not part of the first release. The first
  registration method is email address plus password.
- Email verification, password-reset messages, and other outbound email
  delivery are deferred to a later release.
- Users access relay jobs through that authenticated session.
- Login persists securely across routine app restarts and locks, and ends only
  on explicit sign-out or a server-side security invalidation.
- The product uses BYOK: every supported model has one user-configured API key.
  The service encrypts each key at rest and uses it only for that user's
  selected model request; it never returns the plaintext key.
- The client settings screen remains the configuration surface. Its Base URL
  and model-profile values are server-managed per user; Base URLs remain
  user-enterable but are subject to strict relay validation and egress policy.
- The relay is an ephemeral durable-delivery service rather than a cloud chat
  history. Local RDB remains the durable conversation history after recovery.
- Completed but unacknowledged relay jobs have a maximum seven-day retention
  period; acknowledged jobs are eligible for prompt deletion.
- There are no existing users to migrate, so the release begins with empty
  local history and server-side model profiles after registration.

## Open decision

No blocking product decisions remain. Deployment credentials and concrete
hosting configuration are implementation-time operational inputs.
