# 糖包技术设计

## 1. Design Summary

糖包采用单模块 HarmonyOS Stage 工程、ArkTS 与 ArkUI V2 状态管理。应用是纯客户端：界面、会话、附件和设置保存在本机，请求直接发送到用户配置的 Responses API 服务。

核心原则：

1. 只实现 Sol/Terra 与 `/responses` 所需的最小能力，不建设通用多供应商框架。
2. 原始 API payload 只在协议层解码一次，其他层只使用类型化领域事件和实体。
3. API Key 只存在于 HarmonyOS 安全凭据存储和单次请求内存中，不进入普通持久化与日志。
4. 页面完全自定义；系统 Kit、OHPM 组件和少量 MIT 代码负责成熟的底层能力。
5. 所有外部依赖通过本地适配器封装，确保可替换和可测试。

## 2. Platform Baseline

- DevEco Studio 6.1.1 Release。
- compile/target SDK：HarmonyOS 6.1.1 / API 24。
- compatible SDK：HarmonyOS 6.1 / API 23。
- 运行设备：phone；首要真机 nova 14 / HarmonyOS 6.1.0.117 SP8。
- UI：ArkUI 声明式页面、Navigation/NavigationStack、V2 状态装饰器。
- 构建：单 `entry` 模块，首版不拆 HSP/HAR。
- 代码内部标识与文档使用英文；用户界面使用简体中文。

实现只依赖 API 23 已稳定能力；如果引用 API 24 独有接口，必须使用能力检测或替代路径，不能破坏 API 23 真机安装与运行。

## 3. Architecture

```text
ArkUI Pages / Components
        ↓ typed UI actions and view state
Application Use Cases / Stores
        ↓ domain commands and entities
Domain Models / Policies
        ↓ ports
Infrastructure Adapters
  ├─ Responses API + SSE
  ├─ relationalStore
  ├─ Asset Store
  ├─ Preferences
  ├─ PhotoViewPicker / CameraPicker / Image Kit
  └─ URL launcher / filesystem
```

### 3.1 UI layer

Owns rendering and user interaction only:

- onboarding/configuration
- chat page and composer
- session drawer
- settings and usage statistics
- image preview
- Markdown and citation rendering

UI components consume `ChatViewState`, `SessionListItem`, `ModelOption`, `UsageSummary` and typed actions. They do not know RDB column names, Authorization headers or raw Responses JSON.

### 3.2 Application layer

Coordinates use cases:

- `CompleteOnboarding`
- `SendMessage`
- `StopGeneration`
- `RegenerateLastAnswer`
- `SwitchModel`
- `RenameSession`
- `DeleteSession`
- `ClearAllData`
- `TestModelConnection`
- `LoadUsageSummary`

Application stores own observable screen state and call domain services through interfaces. One reducer owns request lifecycle transitions, so `idle → preparing → streaming/thinking/searching → completed/failed/cancelled` is not duplicated across components.

### 3.3 Domain layer

Contains stable types and policies:

- sessions, messages, attachments and tool activity
- model profiles and reasoning options
- context-window selection (latest 12 turns)
- title generation
- request state reducer
- token usage aggregation
- error taxonomy

No HarmonyOS UI or database import is allowed in domain files.

### 3.4 Infrastructure layer

Implements ports for:

- network streaming and Responses encoding/decoding
- safe credential access
- relational persistence
- Preferences
- image acquisition and normalization
- attachment files
- link opening

## 4. Proposed Directory Structure

```text
entry/src/main/ets/
  app/
    EntryAbility.ets
    AppBootstrap.ets
    AppRouter.ets
  pages/
    OnboardingPage.ets
    ChatPage.ets
    SettingsPage.ets
    UsagePage.ets
  components/
    chat/
      ChatHeader.ets
      SessionDrawer.ets
      MessageList.ets
      MessageBubble.ets
      MessageComposer.ets
      ReasoningSelector.ets
      ModelSelector.ets
      EmptyChatSuggestions.ets
      SearchSources.ets
    media/
      AttachmentStrip.ets
      ImagePreview.ets
    common/
      ErrorBanner.ets
      LoadingRibbon.ets
  application/
    ChatStore.ets
    SessionStore.ets
    SettingsStore.ets
    UsageStore.ets
    RequestStateReducer.ets
    usecases/
  domain/
    chat/
    model/
    settings/
    usage/
    errors/
  infrastructure/
    api/
      ResponsesClient.ets
      ResponsesRequestBuilder.ets
      ResponsesEventDecoder.ets
      SseLineDecoder.ets
      HttpStreamTransport.ets
    database/
      TangbaoDatabase.ets
      schema/
      repositories/
    security/
      ApiKeyVault.ets
    preferences/
      AppPreferences.ets
    media/
      SystemImagePicker.ets
      ImageNormalizer.ets
      AttachmentFileStore.ets
    platform/
      UrlLauncher.ets
  design/
    DesignTokens.ets
    ThemePalette.ets
  utils/
```

Files may be consolidated during the first implementation pass when a type is used only once. The structure is a boundary map, not a requirement to create empty abstractions.

## 5. Core Domain Contracts

### 5.1 Model profile

```ts
type ModelKind = 'terra' | 'sol'
type ReasoningEffort = 'medium' | 'high' | 'xhigh'

interface ModelProfile {
  kind: ModelKind
  modelId: string
  displayName: string
  keyAlias: string
  supportsVision: boolean
  supportsWebSearch: boolean
  supportedEfforts: ReasoningEffort[]
}
```

Initial profiles:

- Terra: `gpt-5.6-terra`, `Terra · 日常`, default `medium`.
- Sol: `gpt-5.6-sol`, `Sol · 强力`, default `medium` until changed by the user.

The profile stores a key alias, never an API Key value.

### 5.2 Session and message

```ts
type MessageRole = 'user' | 'assistant'
type MessageStatus = 'pending' | 'streaming' | 'completed' | 'failed' | 'cancelled'

interface ChatSession {
  id: string
  title: string
  modelKind: ModelKind
  createdAt: number
  updatedAt: number
}

interface ChatMessage {
  id: string
  sessionId: string
  role: MessageRole
  text: string
  status: MessageStatus
  modelKind?: ModelKind
  reasoningEffort?: ReasoningEffort
  inputTokens: number
  outputTokens: number
  totalTokens: number
  createdAt: number
  updatedAt: number
}
```

Attachments and search sources are separate records so message text remains stable and no consumer needs to parse embedded JSON strings ad hoc.

### 5.3 Stream events

Only `ResponsesEventDecoder` receives `unknown` payloads. It emits a closed union:

```ts
type ResponseStreamEvent =
  | { kind: 'started' }
  | { kind: 'textDelta'; delta: string }
  | { kind: 'reasoningStarted' }
  | { kind: 'searchStarted'; query?: string }
  | { kind: 'searchSources'; sources: SearchSource[] }
  | { kind: 'usage'; usage: TokenUsage }
  | { kind: 'completed' }
  | { kind: 'failed'; error: AppError }
```

The decoder uses an exhaustive switch on the Responses `type` field. UI, stores and repositories must not cast raw payload fields themselves.

## 6. Data Flow

### 6.1 Send text/image message

```text
Composer input
  → validate text + 0..4 normalized attachments
  → create local user message and placeholder assistant message
  → select latest 12 turns
  → resolve current model profile
  → read matching API Key from ApiKeyVault
  → build typed Responses request
  → stream HTTP bytes
  → SSE line decoder
  → Responses event decoder
  → request reducer updates ChatStore
  → throttled UI render + periodic local checkpoint
  → final RDB transaction stores message, sources and usage
```

Validation ownership:

- composer validates user-visible limits
- image normalizer validates and transforms binary content
- request builder validates domain request completeness
- event decoder validates external payload shape
- repository validates persistence invariants

### 6.2 Model switch

```text
User selects model
  → SessionStore updates session.modelKind
  → Preferences records last selected model
  → next SendMessage resolves the new key alias and model ID
  → previous messages remain unchanged
```

Messages record the model actually used, so a mixed-model conversation remains auditable.

### 6.3 Automatic search

Every request declares:

```json
{
  "tools": [{ "type": "web_search" }],
  "tool_choice": "auto",
  "include": ["web_search_call.action.sources"]
}
```

When search events arrive, the reducer changes the visible activity state to `searching`. Sources are normalized by URL and stored separately. Text annotations reference the normalized source records. If the service rejects the tool, the application retries once without `web_search`, marks search capability unavailable for that model during the current app session, and tells the user that the answer was generated without networking.

### 6.4 Context selection

- Select at most the latest 12 complete user/assistant turns.
- Exclude failed or cancelled assistant placeholders.
- Send text for prior turns.
- Include images only for the current user message.
- Keep the fixed `instructions` outside the user message list.
- Set `store: false` by default. If the compatibility endpoint explicitly rejects this field, retry without it and record a non-secret capability flag; the UI must not promise server-side retention behavior that the provider does not document.

## 7. Responses API Design

### 7.1 Request shape

```json
{
  "model": "gpt-5.6-terra",
  "instructions": "<fixed concise Chinese assistant instructions>",
  "input": [],
  "reasoning": { "effort": "medium" },
  "tools": [{ "type": "web_search" }],
  "tool_choice": "auto",
  "include": ["web_search_call.action.sources"],
  "store": false,
  "stream": true
}
```

The request builder is the only owner of wire field names. It maps domain types to Responses content parts:

- user text → `input_text`
- current images → `input_image` with Data URL and `detail: "auto"`
- assistant history → assistant message text only

### 7.2 Streaming transport

Use HarmonyOS NetworkKit HTTP `requestInStream` with `dataReceive`, `dataEnd` and cancellation.

Transport requirements:

- never assume TCP chunks align with SSE lines
- keep incomplete UTF-8 bytes and incomplete lines between callbacks
- accept CRLF and LF
- ignore comments/empty SSE fields
- parse each `data:` JSON payload independently
- normally complete on `response.completed`
- allow up to 2,048 chunks / 8 MiB of unvalidated pre-status data; after a typed `response.created` / `response.in_progress` frame, forward non-terminal deltas immediately even if NetworkKit delays the status promise until `dataEnd`, while usage/completion/failure remain gated on a confirmed 2xx status
- treat validated `response.output_text.done` as a compatibility completion only when a clean 2xx close omits the trailing `response.completed`; if no prior delta exists, use its final `text` exactly once
- tolerate a normal connection close after completion
- optionally tolerate `[DONE]`, but never use it as proof of completion
- expose cancellation that closes the request and transitions state once

### 7.3 Response events handled in MVP

- lifecycle: created, in progress, completed, failed, error
- output item/content part added/done
- output text delta/done
- reasoning item/status only for user-visible activity, not raw content
- web search call/status/action/sources
- message URL citation annotations
- usage totals

Unknown event types are logged only by type name at debug level and otherwise ignored, so new provider events do not crash the chat.

## 8. Security and Privacy

### 8.1 API Key storage

Use `@kit.AssetStoreKit` through `ApiKeyVault`:

- aliases: `tangbao.api_key.sol`, `tangbao.api_key.terra`
- add/update/query/remove operations centralized in one adapter
- returned secret held only for request construction and released from references immediately after headers are created
- no method returns all secrets or exposes them to UI state
- test-connection UI reports only configured/not configured and success/failure
- new assets use normal Asset Store lifetime with `DEVICE_FIRST_UNLOCKED` and no `Tag.IS_PERSISTENT`/`STORE_PERSISTENT_DATA`; the local debug profile cannot provision persistent-after-uninstall storage, while normal records are verified to survive process restart and local overwrite install until explicit reset
- onboarding and Settings replacement-key drafts stay only in page-local memory; a
  temporary application background transition preserves them so a second key can
  be copied, while page disappearance and process destruction still clear them

Preferences contain only Base URL, model metadata, last model, last effort and onboarding state.

### 8.2 Logging

Define a single redacting logger facade. Forbidden log values:

- Authorization header
- API Key or masked prefix/suffix that can aid reconstruction
- image Data URL/base64
- full request input
- full response text
- raw provider error bodies

Allowed values include model kind, request phase, HTTP status, sanitized error code, byte counts, event type and duration.

### 8.3 URL safety

- normalize and parse citations before display
- allow only `http:` and `https:`
- reject empty, malformed, `file:`, `data:`, custom and script-like schemes
- display source title/domain, not a raw unbounded URL

## 9. Local Persistence

### 9.1 relationalStore schema v1

Tables:

1. `sessions`
   - id, title, model_kind, created_at, updated_at
2. `messages`
   - id, session_id, role, text, status, model_kind, reasoning_effort, token fields, timestamps
3. `attachments`
   - id, message_id, local_path, mime_type, width, height, byte_size, created_at
4. `search_sources`
   - id, message_id, title, url, domain, start_index, end_index
5. `tool_activities`
   - id, message_id, kind, display_text, status, created_at

Indexes:

- sessions(updated_at DESC)
- messages(session_id, created_at)
- attachments(message_id)
- search_sources(message_id)

Repository APIs return domain entities and own all row mapping. No page or store reads a `ResultSet` directly.

### 9.2 Transaction rules

- create user + assistant placeholder in one transaction
- finalize assistant text, status, usage and sources in one transaction
- the native `createTransaction()` owns every enclosed query and write; never issue those statements through the parent `RdbStore`
- delete session and dependent records in one transaction, then remove attachment files
- if file removal fails, record a cleanup retry; never restore deleted chat rows solely because a cache file remains
- clear-all removes RDB rows, attachment directory and non-secret conversation preferences; keys remain unless the user explicitly chooses “reset app configuration”

### 9.3 Stream checkpointing

Do not write every text delta. Update UI in memory and checkpoint assistant draft at a throttled interval (for example 500–1000 ms) plus final completion. This avoids excessive RDB writes while preserving a recoverable partial answer if the process is interrupted.

## 10. Image Pipeline

```text
PhotoViewPicker / CameraPicker URI
  → acquire the granted read-only descriptor (nova 14 uses `fileIo.openSync` only for this step)
  → copy bounded chunks through short-read/short-write loops until EOF
  → ImageSource decode and validate
  → apply orientation
  → scale longest edge to at most 2048 px
  → preserve PNG only when transparency is required; otherwise JPEG quality ~82
  → enforce per-image output cap (target ≤ 512 KiB after nova 14 upload validation)
  → save normalized attachment
  → encode current attachments as Data URLs at request time
```

If normalization cannot produce a valid bounded image, block sending and show a local error. Image base64 must never be persisted in RDB.

PhotoViewPicker staging may use `openSync` only to acquire nova 14's granted read-only descriptor; it must not synchronously read or copy image bytes, nor assume the URI supports `stat`/`copyFile`. It uses bounded asynchronous File Kit reads and writes, closes both handles in `finally`, and deletes any partial destination on failure.

## 11. UI and Visual System

### 11.1 Navigation

- Root decides between Onboarding and Chat based on non-secret onboarding flag plus presence of both key aliases.
- Chat uses a left session drawer, one centered combined model/effort selector and a right new-chat action. The transcript does not repeat the session title/time above messages; those remain available in the drawer.
- The composer is one compact 48vp interaction row when no attachment is present and expands only for attachment count/preview or an inline error.
- Settings is reached from the drawer footer.
- Image preview is a modal/sheet route and remains replaceable if the third-party preview package is removed.
- Chat failure banners select fixed Chinese copy from `AppError.kind` (authentication, rate limit, timeout, network, invalid request, interruption, storage); provider or native error text is never rendered.

### 11.2 Design tokens

Light theme:

- background `#F7F7FB`
- surface `#FFFFFF`
- primary / sugar violet `#7667F2`
- accent / berry `#F06B86`
- primary text `#202230`
- secondary text `#74788C`

Dark theme:

- background `#11131A`
- surface `#1B1E28`
- primary `#A99FFF`
- accent `#FF87A0`
- primary text `#F4F5FA`
- secondary text `#AEB2C2`

The initial release always selects the light palette, regardless of the
HarmonyOS system color mode. The dark palette remains available for a future
in-app theme selector. System font scaling continues to follow the platform
configuration.

Typography uses HarmonyOS Sans/system font with distinct roles:

- display/navigation: medium weight
- body/messages: regular weight and relaxed line height
- code: system monospace
- usage/captions: compact secondary style

### 11.3 Signature element

The single memorable element is the “sugar-wrapper ribbon”: a narrow, soft violet-to-clear light band that moves once along the active assistant bubble while content is streaming. It does not appear on static cards or every button. When reduced motion is enabled, replace it with a static accent edge.

### 11.4 Message rendering

Wrap `@cangjie-tpc/markdown_hybrid` behind `MarkdownRenderer`:

- streaming updates render sanitized native text so API-24 does not rebuild/re-measure the Markdown component per delta; terminal status performs one final Markdown parse
- raw HTML disabled or rendered as plain text
- links go through `UrlLauncher`
- code blocks expose copy action
- renderer theme comes only from design tokens
- if the dependency fails API 23/24 validation, swap the adapter without changing message entities or pages

## 12. Error Model

```ts
type AppErrorKind =
  | 'networkUnavailable'
  | 'timeout'
  | 'authentication'
  | 'rateLimited'
  | 'invalidRequest'
  | 'unsupportedCapability'
  | 'imageInvalid'
  | 'storageFailure'
  | 'cancelled'
  | 'unknown'
```

One mapper converts HTTP status/provider error codes to `AppError`. UI copy is selected by `AppErrorKind`, not by matching provider message strings.

Recovery examples:

- authentication → “检查当前模型的密钥” and open settings
- rate limit → retry action, no automatic retry storm
- web search unsupported → retry once without tool and explain degradation
- interrupted stream → keep partial text, mark interrupted, offer regenerate
- invalid image → remove/replace the affected attachment

## 13. Performance

- Lazy list/data source for sessions and messages.
- Coalesce text delta rendering to approximately one UI update per frame or 30–60 ms.
- Do not run Markdown analysis during active streaming; coalesce plain text updates, then run one terminal analysis.
- Avoid base64 creation until immediately before request; release after request construction.
- Load attachment thumbnails, not full images, in the message list.
- Keep the first screen free of document parsers, WebView and unused provider registries.

## 14. Reuse Boundaries and Licenses

### Runtime dependencies

- `@cangjie-tpc/markdown_hybrid` 1.3.6, Apache-2.0.
- `@lyb/media-preview` 1.3.x, Apache-2.0, optional behind adapter.

### Source reference

Cube Chat: <https://github.com/LongLiveY96/chatcube>, inspected commit `fd729d0f5c607763adc8ce054ad29171c66c78dc`, MIT.

Only narrow logic may be copied/adapted:

- SSE chunk/line handling
- relevant Responses event parsing
- citation/source normalization patterns
- system picker integration patterns

Copied files or substantial adapted blocks must carry source/commit/license comments. The repository must include `THIRD_PARTY_NOTICES.md` and retain all required license text.

## 15. Validation Strategy

### Unit tests

- SSE lines split across arbitrary byte chunks and UTF-8 boundaries
- multiple events in one chunk and one event across many chunks
- Responses event decoder for text, search, citation, usage, completed and failure events
- unknown event compatibility
- request builder for model/key/effort/history/images/tools
- 12-turn context selection
- title truncation
- URL scheme validation
- error mapping
- token aggregation
- image limit and metadata validation

### Repository tests

- schema creation and migration from empty database
- session/message/source/attachment round trip
- transaction rollback
- cascade-style delete behavior and cleanup queue
- no API Key column/value exists

### Integration tests

- sanitized real-service probes for Sol and Terra
- stream completion without `[DONE]`
- `medium/high/xhigh`
- image input with normalized image
- automatic/required search and source parsing
- search rejection fallback

### UI/real-device tests

- onboarding and masked key state
- drawer/session management
- model and effort switching
- keyboard, long text, Markdown and code blocks
- four-image selection and camera capture
- dark mode, large font, reduced motion
- background/foreground interruption behavior
- install and run on nova 14

## 16. Rollout and Rollback

- First milestone is a signed, installable shell with onboarding and local storage.
- Network features are enabled incrementally: text → model/effort → image → search.
- Each external dependency is behind an adapter; rollback means replace/disable the adapter without changing domain contracts.
- Web search and image support have runtime capability flags. A provider regression degrades the feature instead of making all chat unavailable.
- Database schema changes use numbered migrations; a failed migration stops startup with a recoverable error rather than silently recreating and losing data.
- No destructive data migration or automatic key reset is allowed in the MVP.
