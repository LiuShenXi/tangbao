# Phase F3 Chat Orchestration Verification

## Delivered boundary

- `ChatOrchestrator` is the sole process-wide owner of one active text stream.
  It creates a completed user row and empty streaming assistant row atomically,
  routes typed Responses events through the shared request reducer, publishes a
  safe in-memory `ChatViewState`, and coalesces non-terminal UI notifications
  at 50 ms.
- A Preferences-backed runtime settings projection supplies the canonical base
  URL plus dynamic Sol/Terra model metadata and saved efforts. Fixed credential
  aliases and capability flags remain attached to bundled profiles. The
  orchestrator receives neither an API key nor a vault handle.
- `ResponsesNetworkAdapter` is a stream-only domain adapter over
  `ResponsesStreamTransport`. F3 passes `currentImages: []`; connection tests
  remain owned by the Phase-E `ConnectionProbe`.
- The repository now stores an opaque streaming owner token. Checkpoints and
  finalization update only the matching active owner, so a late callback cannot
  overwrite a retry/regenerate run with the same assistant ID. Schema v2 adds
  this nullable token with a non-destructive v1 migration.
- Manual retry and regenerate reuse the existing user and assistant IDs, clear
  the old assistant text/usage/sources/tool summaries, and exclude their target
  turn from request history. New/existing messages use the latest 12 complete
  text turns only.
- Stop stores partial text as `cancelled`. Early stream close/background stores
  `interrupted`; foreground performs no automatic retrieve, replay, or resume.
  Clear/delete/reset paths cancel the active transport/checkpoint before data
  invalidation, and late events are ignored.

## Automated verification

- Local Node contract runner: **43 passing cases** (the prior 33 plus 10 F3
  cases covering safe settings, all six model/effort combinations, 50 ms
  publishing, checkpoint-before-finalization, completion without `[DONE]`,
  stop, failure, retry, regenerate, double-send, background interruption, and
  clear/late-event invalidation).
- `entry@ohosTest` compiled and packaged successfully.
- A clean production `assembleApp` completed successfully.
- The API 24 emulator at `127.0.0.1:5555` installed the generated debug HAP
  and launched `com.monas.tangbao` / `EntryAbility` successfully.

## Intentional limitations

- F3 is text-only. Image normalization and Data URL generation remain Phase H.
- Search source rendering/fallback policy remains Phase I, although safe search
  activity/source projections are preserved by the orchestrator.
- No real Responses provider request, API key, base URL, or Codex connection
  profile was accessed during this verification. The install/launch evidence is
  a local emulator smoke only, not provider validation.
- The minimal `ApplicationRuntime` chat service exposes state/commands for a
  later ChatPage integration; Phase G remains responsible for the polished
  interactive chat UI.
