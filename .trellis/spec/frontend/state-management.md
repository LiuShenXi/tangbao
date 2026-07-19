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
- `send` atomically creates the user message and streaming assistant placeholder before network work. It selects completed text history only, retains at most 12 turns, and flags `contextTruncated` when older completed turns were omitted.
- Model selection changes the next request and persists per-model effort; it does not relabel historic messages. Restart/regenerate reuses the assistant row rather than creating a branch.
- Request state transitions occur through `RequestStateReducer`: `idle -> preparing -> thinking/searching/streaming -> completed|failed|cancelled|interrupted`. UI publishes are coalesced every 50 ms while persistence checkpoints remain application-owned.
- `AttachmentDraftService` owns one unsent session draft. `finalize(userMessageId)` transfers the same normalized files to the local turn; if `createStreamingTurn` rejects, `restore(finalized)` returns the files to the composer. Current draft images alone are encoded into the request; historic images are never resent.
- Search availability is a process-local model capability. For a typed `searchUnsupported` error only, retry once without the tool, clear current sources, mark that model unavailable for the session, and show a typed fallback notice. Authentication, rate limit, and generic invalid requests do not take this path.
- Live and reopened citation state is typed `SearchSource` records. Persisted/reloaded sources are projected by message id and normalized again before presentation.

### 4. Validation & Error Matrix

| Condition | Orchestrator result | Page state |
| --- | --- | --- |
| second send during active run | `false` | keep existing run/draft unchanged |
| stop | terminal `cancelled`, partial text finalized | button returns to send/retry affordance |
| background/destroy | terminal `interrupted`; late events ignored | safe retry state, no resurrected stream |
| local turn write fails after finalizing draft | restore finalized images, return `false` | re-list thumbnails and show generic error |
| image unavailable at request build | typed invalid-image failure | retain actionable retry/remove path; no native detail |
| explicit tool incompatibility | exactly one tool-free retry | source list clears; fallback notice visible |
| session rename/delete during stream | `false` / management unavailable | no competing session mutation |

### 5. Good / Base / Bad

- Good: derive `isGenerating()` exclusively from typed request phase and gate all composer/session mutations with it.
- Good: keep a local `pinnedToBottom` and `unreadMessageCount` because they are visual behavior, while message/sources/request data comes from the snapshot.
- Base: a detail-sheet visibility flag can be component-local `@State`.
- Bad: independently writing `requestPhase` in each callback, storing a Data URL in AppStorage, or resending prior attachments because the history contains their message.

### 6. Tests Required

- `ChatOrchestratorContractCases.ets` must cover start, every model/effort snapshot, coalesced publish/checkpoint, stop, failure/retry, regenerate, double-send rejection, interruption/late event rejection, and idle session management.
- For media, cover current-draft-only image encoding, a four-image request, retry without file duplication, and draft restore after local persistence failure.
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
- Register `registerSensitiveDraftClearer` on appear, clear drafts/unregister on disappear, and invoke all clearers from `EntryAbility.onBackground` and destruction. Do not use a global string to survive navigation.
- Connection test success is keyed by model and integer revision. Changing shared Base URL invalidates both; changing a model id/key invalidates only that model. Ignore a result whose captured revision is stale.
- Save a changed connection only after the matching current revision was tested. Usage is a read-only local completed-response summary; it contains no provider price estimate or key data.
- Clear chats deletes local conversation/attachment data only. Reset all separately removes credentials, non-secret settings, and chats after confirmation.

### 4. Validation & Error Matrix

| Condition | Required result |
| --- | --- |
| default URL merely displayed on first launch | not treated as configured at boot |
| missing model key during onboarding | `invalid_draft`; preserve local form for correction |
| stale test result | ignore it; never overwrite newer field revision |
| changed Base URL | both tests become idle/required |
| changed Terra key/model only | Terra requires test; Sol verification remains valid |
| save without current test for changed connection | `ConfigurationFailure('not_tested')` |
| clear chats | keys remain configured |
| reset all | return bootstrap to onboarding and clear local drafts |

### 5. Good / Base / Bad

- Good: password input uses `InputType.Password`, `enableAutoFill(false)`, no copy, no password icon, and a configured/not-configured label.
- Base: `reducedMotion` may be linked between `Index` and Settings because it is visual-only state.
- Bad: persist a replacement key in Preferences/AppStorage, show masked characters as a saved value, or invalidate Sol after an untouched Terra-only edit.

### 6. Tests Required

- Extend `ConfigurationContractCases.ets` for revision invalidation, stale-result rejection, save gate, empty-key retain semantics, clear-chats versus reset-all, and snapshot secrecy.
- Run the isolated Asset Store/Preferences smoke suite on an API-24 emulator; it must use temporary aliases/sentinels only and remove them in `finally`.
- Manually verify onboarding interruption/resume, wrong key, bad endpoint, timeout, one-key-only state, and screenshot/log absence of secrets.

### 7. Wrong vs Correct

```ts
// Wrong: turn a page field into global state.
AppStorage.setOrCreate('tangbao.terraKey', this.terraKey);

// Correct: keep it local and pass it only to the typed commit/test boundary.
await service.test({ modelKind: 'terra', credentialOverride: this.terraKey, ...input });
```
