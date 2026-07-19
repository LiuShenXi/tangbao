# Frontend Directory Structure

## Actual Layout

```text
entry/src/main/ets/
  entryability/       # UIAbility bootstrap and safe AppStorage publication
  pages/              # Index, OnboardingPage, ChatPage, SettingsPage
  components/
    chat/             # Message list, Markdown, source list, drawer, attachments
    common/           # Pure presentational components such as SugarWrapperRibbon
    settings/         # Read-only usage presentation
  application/
    chat/             # ChatViewState, ChatOrchestrator, UI projections
    configuration/    # page-facing configuration interface and service
    media/            # composer draft and picker-normalisation coordination
  design/             # palette, semantic tokens, system font scaling
  domain/             # entities, policies, ports; no ArkUI imports
  infrastructure/     # Kit adapters, persistence, network, media, security
```

Use PascalCase `.ets` files for ArkUI pages/components/classes. Put a UI-only projection beside its application owner, not in a page: for example, `ChatUiContracts.ets` owns generation labels, Markdown plan, list-diff policy, and source-by-message projection.

`pages/Index.ets` is the only `@Entry` root. It selects Onboarding, Chat, or Settings beneath one `Navigation` tree; pages and components must never introduce a second root build or bootstrap their own application container.

## Scenario: UI-to-Application Projection Boundary

### 1. Scope / Trigger

Use this scenario when a page needs a new application value or action. It prevents a page from learning RDB schema, native picker state, raw provider events, or secure-store details.

### 2. Signatures

```ts
interface ChatViewState {
  session?: ChatSession;
  messages: Array<ChatMessage>;
  request: RequestState;
  messageSources: Array<SearchSource>;
  selection?: ModelSelection;
  contextTruncated: boolean;
}

subscribe(listener: (state: ChatViewState) => void): () => void
getSnapshot(): ChatViewState
```

`ApplicationRuntime.ets` may inject a narrow `ConfigurationPageService` or `ChatOrchestrator`; it must not publish a `UIAbilityContext`, Kit handle, `ResultSet`, or credential-bearing service in `AppStorage`.

### 3. Contracts

- `pages/` renders typed view data and calls application commands only.
- `components/` receive typed `@Prop` data and callbacks. They do not import application containers or repositories.
- `application/` adapts domain/persistence/network outputs to the view; it owns command ordering and error mapping.
- `domain/` and `infrastructure/` remain outside ArkUI. Do not move a storage mapping or URL policy into a page for convenience.
- Add source links in imports rather than duplicating a label, source normalizer, or model display mapping in multiple components.

### 4. Validation & Error Matrix

| Condition | Boundary result | UI result |
| --- | --- | --- |
| runtime has not been injected | page gets `undefined` | fixed recovery message; no Kit fallback |
| active stream | orchestrator returns `false` for idle-only commands | disable/ignore session management action |
| session absent | `openSession` returns `false` | keep current projection; show generic recoverable state |
| adapter/provider failure | application maps to typed safe state | never render raw exception/body |

### 5. Good / Base / Bad

- Good: add `messageSources` to `ChatViewState`, populate it in the orchestrator, and render it through `sourcesForMessage`.
- Base: a one-page visual toggle may remain private `@State` when no other layer needs it.
- Bad: query `RelationalChatRepository` from `ChatPage` to find sources or read credentials in a component.

### 6. Tests Required

- Extend `ChatUiContractCases.ets` when a projection affects rendering, ordering, source selection, or list identity.
- Extend `ChatOrchestratorContractCases.ets` when a command changes lifecycle, persistence, or stream ownership.
- Compile `entry@ohosTest` with `scripts/build.ps1 -Task domainTests` after a cross-layer UI contract change.

### 7. Wrong vs Correct

```ts
// Wrong: page owns repository knowledge.
const sources = await repository.listSearchSources([message.id]);

// Correct: page consumes a stable typed projection.
SearchSources({ sources: sourcesForMessage(this.messageSources, message.id) });
```
