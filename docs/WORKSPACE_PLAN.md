# Tangbao workspace plan

This is the maintenance map for the relay-backed release. It separates source
ownership and commits so a reliability fix, mobile UX change, or deployment
change can be reviewed and reverted without mixing unrelated concerns.

## Source ownership

| Area | Primary paths | Responsibility |
| --- | --- | --- |
| Relay service | `relay/src/`, `relay/test/`, `relay/README.md` | authenticated job API, encrypted ephemeral delivery, worker execution, egress, safe diagnostics |
| Mobile durability | `entry/src/main/ets/application/chat/`, `domain/relay/`, `infrastructure/network/`, `infrastructure/persistence/` | idempotent turns, cancellation, replay cursor, RDB migration, session refresh |
| Chat experience | `entry/src/main/ets/pages/`, `components/chat/`, `application/chat/ChatUiContracts.ets` | Send/Stop lifecycle, structured progress, citations, terminal rendering, accessibility |
| Media | `domain/media/`, `infrastructure/media/`, persistence cleanup | bounded local image lifecycle and relay upload input |
| Specifications and release evidence | `.trellis/spec/`, `docs/`, `README.md` | executable contracts, user-visible capability map, build and device gates |

## Commit plan

1. **Relay runtime hardening** — provider/worker cancellation and lease safety,
   egress DNS pinning, deployment configuration, safe diagnostics, and relay
   unit/integration coverage.
2. **Mobile durable delivery** — RDB v7 cancellation metadata, numeric row
   decoding, serialized refresh rotation, replay application/ACK recovery, and
   client contract coverage.
3. **Chat progress and media UX** — typed progress timeline, terminal-only
   direct images, immediate New Chat, 2 MiB image normalization, and ArkUI
   tests.
4. **Immediate Stop + documentation** — first-tap local terminal semantics,
   regression test for a delayed relay cancel, product map, workspace plan, and
   code-spec synchronization.

Each group is intentionally independently buildable. The final verification
gate reruns the complete mobile and relay suites across the staged tree rather
than relying on each commit's local test result alone.

## Operating rules

- Do not place API keys, bearer/refresh values, prompts, provider frames,
  image data, device logs, or signing material in source control or project
  documentation.
- `build-profile.json5` is machine-local signing configuration. Keep private
  paths, certificates, profiles, and passwords local; use an ignored overlay
  or local index skip-worktree rule instead of committing them.
- For relay changes, verify the full path: client durable write -> authenticated
  relay endpoint -> PostgreSQL event/terminal -> local replay -> terminal ACK.
- For visible chat changes, verify both contract cases and a signed-device
  interaction. A build or screenshot does not prove an authenticated recovery
  path.

## Next maintenance checkpoints

1. Keep terminal relay jobs observable through safe aggregate logs until the
   device ACK is confirmed, then rely on normal reaping.
2. Add a device automation/smoke harness only if it can drive the real signed
   app without recording message content or credentials.
3. Before any new provider activity is displayed, add a typed, bounded event
   contract and its persistence/reopen test; never render provider text
   directly as “thinking”.
