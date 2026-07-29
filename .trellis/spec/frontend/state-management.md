# ArkUI State Management

Tangbao separates visual-local ArkUI state from process-local application state and persistent platform state. A page is never a store for credentials, provider events, RDB rows, or attachment bytes.

## Scenario: Single-Activity Chat State and Composer Ownership

### 1. Scope / Trigger

Apply when adding a chat action, request phase, streaming field, session action, image behavior, source display, or history restoration. The lifecycle must remain owned by one `ChatOrchestrator`, not reconstructed independently by components.

### 2. Signatures

```ts
interface ChatSendInput {
  text: string;
  sessionId?: string;
  modelKind?: ModelKind;
  effort?: ReasoningEffort;
}

interface ChatSelectionInput { modelKind: ModelKind; effort?: ReasoningEffort; }

interface ChatViewState {
  session?: ChatSession;
  messages: Array<ChatMessage>;
  messageAttachments: Array<Attachment>;
  messageSources: Array<SearchSource>;
  request: RequestState;
}

listDraftAttachments(): Array<NormalizedImage>
addDraftPhotos(): Promise<MediaAcquisitionResult>
addDraftCameraPhoto(): Promise<MediaAcquisitionResult>
removeDraftAttachment(id: string): Promise<boolean>
send(input: ChatSendInput): Promise<boolean>
stop(): Promise<boolean>
restartAssistant(id: string, input?: ChatSelectionInput): Promise<boolean>
```

### 3. Contracts

- `ChatOrchestrator` serializes command and event tails, has at most one `activeRun`, and publishes safe snapshot copies. Its `ChatViewState` is the page's sole screen model.
- Terminal handling is a persistence gate: stop accepting events, flush the checkpoint, build the terminal assistant, await `finalizeAssistant()`, then release `activeRun` and publish idle controls. A session reload or next send during that interval returns `false`.
- Terminal request actions are not dispatched before that persistence gate settles. If finalization fails, recover the flushed row as `interrupted` and publish typed `storageFailure` state with the visible answer instead of publishing a memory-only completed row.
- `send` atomically creates the user message and streaming assistant placeholder before network work. It selects completed text history only, retains at most 12 turns, and flags `contextTruncated` when older completed turns were omitted.
- `startNewSession()` first publishes an empty transcript from the current in-memory selection and only then may queue bootstrap configuration work. `ChatPage.newChat()` clears its own draft text/previews in that same turn, so no old composer content survives the visible session switch. Draft disposal, missing bootstrap configuration, and the optional drawer refresh are best-effort follow-up work: their failure leaves the empty state intact and must not reach the page's generic request-error copy.
- The visible composer has exactly two action states: `Send` while idle and `Stop` for every live phase. `send()` synchronously publishes the existing typed `preparing` phase before queued settings/RDB/relay work begins, so the same rendered turn changes to Stop. `PendingSend` is internal only; never add a third waiting button or text affordance. A second Send rejected while a live phase already owns Stop is silent, not a generic failure toast.
- The first `stop()` tap is accepted. It first records durable cancellation intent, then commits the local assistant as `cancelled` before the relay cancel network round trip; the relay cancel continues in the background and cold/foreground recovery retries the same job id if necessary. If no job id exists, recovery excludes the cancelled submission; if `createJob` was already in flight, its eventual binding is cancel-only and never starts a replay.
- Model selection changes the next request and persists per-model effort; it does not relabel historic messages. Restart/regenerate reuses the assistant row rather than creating a branch.
- Request state transitions occur through `RequestStateReducer`: `idle -> preparing -> thinking/searching/streaming -> completed|failed|cancelled|interrupted`. A relay `generating` phase dispatches `generationStarted` and must enter `streaming` before the first text delta arrives; UI publishes are coalesced every 50 ms while persistence checkpoints remain application-owned.
- `AttachmentDraftService` owns one unsent session draft. `finalize(userMessageId)` transfers the same normalized files to the local turn; if `createStreamingTurn` rejects, `restore(finalized)` returns the files to the composer. Current draft images alone are encoded into the request; historic images are never resent.
- `ChatViewState.messageAttachments` is the durable display projection for sent user images. A successful send publishes finalized metadata with the new rows; `openSession()` reloads attachments for every persisted user message before publishing. Clearing the composer draft must never remove the sent-message projection.
- Search availability is a process-local model capability. For a typed `searchUnsupported` error only, retry once without the tool, clear current sources, mark that model unavailable for the session, and show a typed fallback notice. Authentication, rate limit, and generic invalid requests do not take this path.
- A non-retryable `RelayOperationFailure` while creating a job finalizes the already-persisted assistant placeholder as `failed`; it must not be relabeled as `offline` or left in `preparing`. Only a retryable transport/replay failure keeps the stable client turn id active for lifecycle recovery.
- Live and reopened citation state is typed `SearchSource` records. Persisted/reloaded sources are projected by message id and normalized again before presentation.
- `ChatMessageDataSource` keeps `message.id` as domain identity but uses a render key that also includes status, update time, and text length. API-24 `LazyForEach` does not reliably rebind the changed message object when that key stays unchanged, so the updated last row still needs a new presentation key. Request phase and delivery copy are not message fields: when either changes for the active assistant, increment a presentation revision and emit `onDataChange` for that last row even if the message array is unchanged. While streaming, that rebuilt row must use lightweight native `Text`; creating `CJMarkdown` per delta causes visible flicker and repeated full-row measurement. `CJMarkdown` is created once after terminal status for the final parse.
- The transcript list is top-anchored. Do not combine `stackFromEnd`, `maintainVisibleContentPosition`, and repeated `scrollEdge(Edge.Bottom)` calls for `last`-row changes: those mechanisms compete while the active row grows and move the whole conversation by hundreds of pixels. Auto-scroll is limited to an explicit user send or an appended message row; text deltas grow in place, and the streaming-to-terminal renderer swap never triggers auto-scroll.

### 4. Validation & Error Matrix

| Condition | Orchestrator result | Page state |
| --- | --- | --- |
| second send during active run | `false` | keep existing run/draft unchanged |
| new chat while idle | synchronously publish the empty session using the current safe selection | clear page-local draft and previews before any deferred settings/bootstrap work |
| deferred draft/configuration/drawer refresh fails after new chat | resolve the New Chat action with its already-published empty state | keep the empty page; do not render generic request failure copy |
| first Send render turn | synchronous `preparing` publication | composer icon/label changes directly from Send to Stop, before settings/RDB/relay awaits |
| first Stop tap, including immediately after Send | durable local cancellation intent and local `cancelled` terminal | Stop-to-terminal does not wait for a relay HTTP response |
| Stop before relay job id | durable local cancellation intent and local `cancelled` terminal | no job is submitted by cold recovery; an already-created job is cancel-only after binding |
| stop | terminal `cancelled`, partial text finalized | button returns to send/retry affordance |
| background/destroy | terminal `interrupted`; late events ignored | safe retry state, no resurrected stream |
| local turn write fails after finalizing draft | restore finalized images, return `false` | re-list thumbnails and show generic error |
| image unavailable at request build | typed invalid-image failure | retain actionable retry/remove path; no native detail |
| successful image send | finalized attachment appears under its user message immediately | clearing `draftAttachments` does not blank the sent turn |
| reopen image session | repository attachments reload by user message id | thumbnail and answer remain visible without a network request |
| explicit tool incompatibility | exactly one tool-free retry | source list clears; fallback notice visible |
| authentication/generic invalid request | terminal failed with `retryable: false` | actionable copy; no retry button and direct restart returns `false` |
| relay create returns a non-retryable 4xx | terminal failed after local placeholder creation | do not show a perpetual preparing/offline indicator or resubmit on foreground |
| completion while final RDB transaction is delayed | active run remains gated | no stale reload/next send; publish idle only after finalization |
| final RDB transaction throws | recover flushed row as interrupted | keep answer visible, show local-save failure, and reopen/retry from durable text |
| assistant text/status changes under the same message id | last-row `onDataChange` plus a new render key | rebuild only the lightweight streaming row; keep its top position fixed and defer native Markdown until terminal status |
| active phase/delivery copy changes without a text or summary delta | increment the active presentation revision and notify the last row | phase label and three-dot indicator update instead of freezing on the prior summary render |
| session rename/delete during stream | `false` / management unavailable | no competing session mutation |

### 5. Good / Base / Bad

- Good: derive `isGenerating()` exclusively from typed request phase and gate all composer/session mutations with it.
- Good: retain `preparing` as the typed internal live phase but render it through the same Stop control as all other live phases.
- Good: keep a local `pinnedToBottom` and `unreadMessageCount` because they are visual behavior, while message/sources/request data comes from the snapshot.
- Base: a detail-sheet visibility flag can be component-local `@State`.
- Bad: independently writing `requestPhase` in each callback, storing a Data URL in AppStorage, or resending prior attachments because the history contains their message.
- Bad: wait for settings, local persistence, or Relay create before publishing Stop; map a duplicate Send rejection to a generic error; or resubmit a cancelled unbound relay row on recovery.

### 6. Tests Required

- `ChatOrchestratorContractCases.ets` must cover start, every model/effort snapshot, coalesced publish/checkpoint, stop, typed retryability, regenerate, double-send rejection, delayed-terminal-persistence gating, failed-terminal-persistence recovery, interruption/late events, and idle session management.
- It must prove synchronous Send-to-Stop publication, first-tap Stop-to-terminal publication before a delayed relay cancel, durable pre-bind cancellation, and cold recovery exclusion of a cancelled unbound turn.
- It must prove a bootstrap configuration failure cannot reject a New Chat action after the empty state is published.
- Its relay cases must distinguish a retryable create-response loss (retain the idempotency key for cold recovery) from a typed non-retryable create rejection (finalize the placeholder as failed).
- `ChatUiContractCases.ets` must prove message identity remains stable while an updated final row receives a different render key, a phase-only active-row change receives its own presentation revision, streaming selects plain text, final status selects Markdown, and `last`-row updates do not request auto-scroll. `ChatOrchestratorContractCases.ets` must prove a relay `generating` event reaches `streaming` before a text delta. API-24 emulator acceptance must additionally confirm real assistant text grows before completion without moving the answer's first-line Y position.
- For media, cover current-draft-only image encoding, a four-image request, retry without file duplication, and draft restore after local persistence failure.
- For sent-image presentation, assert the immediate snapshot contains the finalized attachment and a reopened session reloads the same message-id projection. Device acceptance must use the real PhotoViewPicker, then send and reopen the session to confirm the thumbnail remains.
- For search, cover no invented activity for ordinary answers, persisted source/tool records, one typed fallback, and non-fallback auth/rate/general invalid failures.

### 7. Wrong vs Correct

```ts
// Wrong: let a component decide a provider error means search is unsupported.
if (errorMessage.includes('search')) retryWithoutTools();

// Correct: only the typed application error owns the one fallback.
if (error.kind === 'searchUnsupported') await this.retryWithoutSearch(run);
```

## Scenario: Non-Sensitive Global State and Sensitive Configuration Drafts

### 1. Scope / Trigger

Apply to onboarding, Settings, AppStorage values, connection testing, usage display, clear/reset actions, and any field that might contain a credential.

### 2. Signatures

```ts
interface SafeConfigurationSnapshot {
  baseUrl: string; terraModelId: string; terraDisplayName: string;
  solModelId: string; solDisplayName: string;
  terraEffort: ReasoningEffort; solEffort: ReasoningEffort;
  terraConfigured: boolean; solConfigured: boolean;
}

interface SettingsCommitInput {
  baseUrl: string; terraModelId: string; terraDisplayName: string;
  solModelId: string; solDisplayName: string;
  terraEffort: ReasoningEffort; solEffort: ReasoningEffort;
  terraKey?: string; solKey?: string;
  terraRevision?: number; solRevision?: number;
}
```

### 3. Contracts

- `AppStorage` is restricted to namespaced process-wide bootstrap/system display values such as `tangbao.bootstrap.phase`, `tangbao.system.isDark`, and `tangbao.system.fontScale`. Do not place secret, masked secret, key length, request header, message body, or provider error there.
- Onboarding/Settings `terraKey` and `solKey` remain local password-field `@State`; `SafeConfigurationSnapshot` returns booleans only. Empty Settings key means retain current secure credential, not delete it.
- A login-time `RelayOperationFailure(authentication)` maps to `ConfigurationFailure('invalid_credentials')`; the page uses one fixed message for both an absent account and a wrong password, while other login failures remain generic. It must never infer account state from a relay response body.
- Register `registerSensitiveDraftClearer` on appear, clear drafts/unregister on disappear, and invoke all clearers from `EntryAbility` destruction. A normal `onBackground` transition must preserve page-local drafts so the user can copy a second credential from another app. Do not persist the drafts or move them into a global string to survive navigation.
- Connection test success is keyed by model and integer revision. Changing shared Base URL invalidates both; changing a model id/key invalidates only that model. Ignore a result whose captured revision is stale.
- Save a changed connection only after the matching current revision was tested. Usage is a read-only local completed-response summary; it contains no provider price estimate or key data.
- Clear chats deletes local conversation/attachment data only. Reset all separately removes credentials, non-secret settings, and chats after confirmation.

### 4. Validation & Error Matrix

| Condition | Required result |
| --- | --- |
| default URL merely displayed on first launch | not treated as configured at boot |
| missing model key during onboarding | `invalid_draft`; preserve local form for correction |
| login with an absent account or wrong password | `invalid_credentials`; show one fixed registration-or-retry message without account enumeration |
| temporary app background during credential entry | preserve both page-local drafts and their current test revisions; write nothing to Preferences, RDB, AppStorage, or logs |
| configuration page disappears or process is destroyed | clear both credential drafts and invalidate their test revisions |
| stale test result | ignore it; never overwrite newer field revision |
| changed Base URL | both tests become idle/required |
| changed Terra key/model only | Terra requires test; Sol verification remains valid |
| save without current test for changed connection | `ConfigurationFailure('not_tested')` |
| clear chats | keys remain configured |
| reset all | return bootstrap to onboarding and clear local drafts |

### 5. Good / Base / Bad

- Good: password input uses `InputType.Password`, `enableAutoFill(false)`, no copy, no password icon, and a configured/not-configured label.
- Good: switching briefly to a password manager leaves both unsaved fields available when the same page resumes, while `aboutToDisappear` and `onDestroy` still clear them.
- Base: `reducedMotion` may be linked between `Index` and Settings because it is visual-only state.
- Bad: persist a replacement key in Preferences/AppStorage, clear both fields on every ordinary background transition, show masked characters as a saved value, or invalidate Sol after an untouched Terra-only edit.

### 6. Tests Required

- Extend `ConfigurationContractCases.ets` for revision invalidation, stale-result rejection, save gate, empty-key retain semantics, typed login failure mapping, clear-chats versus reset-all, and snapshot secrecy.
- Device-smoke the onboarding and Settings lifecycle: background/resume preserves unsaved fields, while leaving the page or destroying the process clears them.
- Run the isolated Asset Store/Preferences smoke suite on an API-24 emulator; it must use temporary aliases/sentinels only and remove them in `finally`.
- Manually verify onboarding interruption/resume, wrong key, bad endpoint, timeout, one-key-only state, and screenshot/log absence of secrets.

### 7. Wrong vs Correct

```ts
// Wrong: clear page-local credential drafts on every temporary background.
onBackground(): void { configuration.clearSensitiveDrafts(); }

// Correct: preserve page-local memory on background; clear on page exit/destroy.
onDestroy(): void { configuration.clearSensitiveDrafts(); }
```
