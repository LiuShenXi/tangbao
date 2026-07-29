# Tangbao product capabilities

This document is the current product-level contract for the relay-backed
HarmonyOS client. It describes deliberately supported behavior, not a promise
that every deployment or device has already passed its release smoke test.

## Conversation lifecycle

1. A Send tap changes the composer in the same render turn from **Send** to
   **Stop**. `preparing` is an internal request phase, not a third visible
   button state.
2. The first Stop tap is accepted immediately. The client saves cancellation
   intent, finalizes the local assistant as `cancelled`, and returns the
   composer to its non-live state before it waits for relay cancellation over
   the network.
3. A relay cancellation request then continues in the background. If the
   device is temporarily offline, the durable `cancel_requested` marker causes
   foreground/cold recovery to retry cancellation for the same relay job
   without reviving the cancelled local assistant.
4. If Stop arrives before a relay job id exists, the local turn is cancelled
   and recovery never submits it. If creation was already in flight, the
   eventual job is cancel-only; it is not replayed as a new answer.

## Durable relay delivery

- The mobile app persists a stable client-turn id, relay job id, and replay
  cursor in local RDB. The relay service, rather than the phone process, owns
  the upstream model stream.
- Relay event application is transactional: the next sequence, locally visible
  assistant state, and cursor advance together. A failed local write retains
  the same cursor so the event can be replayed instead of being acknowledged
  and lost.
- A terminal result is acknowledged only after its local terminal row commits.
  Unacknowledged terminal jobs remain replayable within the relay retention
  window. Backgrounding closes only the device subscription; it does not cancel
  server-side work.
- Refresh credentials rotate. Client refresh operations are serialized so
  startup, foreground, and network recovery cannot invalidate one another with
  stale concurrent refresh requests.

## Safe live progress

- The assistant row has a collapsible **思考过程** timeline. It represents
  product-safe states such as preparing, analysis, web-search activity, and
  generation; active work uses the animated three-dot indicator and reduced
  motion uses the static equivalent.
- Search activities are typed, bounded records and remain visible after a
  conversation is reopened. Search source cards remain separate citations.
- Raw hidden reasoning and raw provider frames are never requested, persisted,
  relayed, displayed, or logged. The timeline must not be represented as
  chain-of-thought.

## Models, privacy, and media

- Registration/login uses a persisted opaque refresh credential. Terra, Sol,
  and Grok profile metadata is server managed; the relay retains encrypted
  per-user API keys and never returns plaintext values to the app.
- The relay is a delivery queue, not cloud chat history. It retains only the
  encrypted material required to complete/replay a job, then reaps it after
  acknowledgement or its bounded expiry.
- A user can attach up to four images. Each normalized image is bounded to a
  2048 px edge and 2 MiB; the app persists only sandbox-relative file metadata,
  never a picker URI or Data URL.
- A completed answer may render at most four validated direct HTTPS PNG/JPEG/
  WebP Markdown image resources outside the Markdown renderer. Pages, social
  links, local/data URLs, and streaming-time image rendering are rejected.

## Verification contract

- Fast contract coverage: `./scripts/build-macos.sh domainTests`.
- Production package coverage: `./scripts/build-macos.sh assembleApp`.
- Relay coverage: `npm run lint`, `npm run typecheck`, `npm test`, and
  `npm run test:runtime` from `relay/`.
- A release still requires the signed physical-device scenarios in
  [docs/release/NOVA14_ACCEPTANCE_CHECKLIST.md](release/NOVA14_ACCEPTANCE_CHECKLIST.md),
  including Send/Stop, recovery, network transition, images, accessibility,
  and system settings. Signing keys, passwords, profiles, and machine-local
  build overlays never belong in source control.
