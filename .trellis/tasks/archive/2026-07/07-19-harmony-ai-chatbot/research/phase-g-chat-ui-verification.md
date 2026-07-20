# Phase G Chat UI Verification

## Delivered scope

- `ChatPage` now subscribes only to the safe `ChatOrchestrator` view state and
  coordinates header selection, composer commands, lazy message rendering,
  pinned-scroll behaviour, generic recoverable errors, and the session drawer.
- The chat header owns the session drawer, Terra/Sol model menu, and new-chat
  entry. Model selection persists through the existing Preferences-backed
  runtime settings and does not mutate an active transport snapshot.
- The composer exposes Standard/Deep/Maximum effort; Maximum carries a latency
  and quota warning. Sending clears the draft only after the runtime accepts
  the command; stop/retry/regenerate use the existing same-ID lifecycle.
- Conversation messages use `List` + `LazyForEach` and an `IDataSource` keyed
  by message ID. Streaming updates emit an `onDataChange` for the last row
  rather than reloading the list. The list uses `stackFromEnd`, `cachedCount`,
  and `maintainVisibleContentPosition`.
- `MarkdownMessage` uses the exact 1.3.6 `CJMarkdown` declaration properties:
  `content`, `isInputEnded`, `incrementalAnalysis`, `config`, `plugin`, and
  `useCangjieComponent`. Only table, strikethrough, and linkify plugins are
  enabled. HTML, media, and LaTex content are removed from the renderer input.
- Markdown link/code/text copy callbacks use a narrow platform adapter. URLs
  are normalized to http/https before an AbilityKit opener is invoked; copying
  uses the API-23-compatible system pasteboard.
- The session drawer is a Stack scrim/overlay with sorted sessions, open/new,
  inline rename, UIContext deletion confirmation, and Settings entry. Rename
  and delete are idle-only at both UI and runtime boundaries; reopen loads the
  complete local message history.

## Validation evidence

- Local Node contract runner: **52 passing cases**. Phase G adds nine cases
  for suggestions, UI labels/statuses, Markdown streaming/final flags and
  sanitation, 500-message final-row notifications, scroll pinning, links,
  large-font scale, per-model effort persistence/current-request isolation,
  and session list/rename/delete/reopen behaviour.
- `entry@ohosTest` compiled and packaged successfully via
  `scripts/build.ps1 -Task domainTests`.
- `scripts/build.ps1 -Task all -DevEcoStudioHome 'C:\Program Files\Huawei\DevEco Studio'`
  completed a clean production build successfully.
- The API-24 emulator at `127.0.0.1:5555` accepted the unsigned debug HAP and
  launched `com.monas.tangbao` / `EntryAbility` successfully.
- A privacy-safe `uitest dumpLayout -a` verified the live `pages/Index`
  onboarding hierarchy, Chinese labels, input hints, and 48+ target geometry.
  No screenshot was captured and no sensitive text was entered.

## Intentional limitations

- Phase H has not supplied photo/camera acquisition or image normalization;
  this text composer deliberately does not yet expose those controls.
- Phase I owns durable source retrieval/rendering. Answer details show the
  current typed source-count placeholder but do not create a citation UI.
- The first-run onboarding gate remains unchanged. No credentials, provider
  configuration, or synthetic preview state were accessed for this Phase G
  verification.
- UI validation uses contracts plus the non-network layout smoke. The synthetic
  chat state is exercised through the UI contracts/fakes because current
  onboarding correctly blocks real chat without credentials. Screenshot capture
  is intentionally omitted because the privacy window can black-frame captures.
