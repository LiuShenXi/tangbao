# ArkUI Component Guidelines

Components are declared `@Component` structs with typed `@Prop`, `@Link`, and `@BuilderParam` contracts. Keep a page as the composition root, use components for a focused visual responsibility, and put reusable visual policy in an application projection rather than duplicate it in builders.

## Scenario: Chat Surface, Composer, Markdown, and Sources

### 1. Scope / Trigger

Apply when changing `ChatPage`, its composer/session drawer, a message renderer, citations, or the streaming list. The user-visible chat surface spans typed application state, local media drafts, safe link opening, and a long-lived ArkUI list.

### 2. Signatures

```ts
@Component
export struct ChatPage {
  @State draft: string = '';
  @State draftAttachments: Array<NormalizedImage> = [];
  private stopSubscription: (() => void) | undefined = undefined;
}

@Component
export struct MarkdownMessage {
  @Prop message: ChatMessage;
  @BuilderParam onOpenLink: (url: string) => void;
  @BuilderParam onRestart: (messageId: string) => void;
}

@Component
export struct SearchSources {
  @Prop sources: Array<SearchSource> = [];
  @BuilderParam onOpenSource: (url: string) => void;
}
```

`ChatPage` obtains `ChatOrchestrator` from `getChatPageService()`, subscribes in `aboutToAppear`, stores the unsubscribe closure, and calls it in `aboutToDisappear`.

### 3. Contracts

- There is one active chat lifecycle per `ChatOrchestrator`. `ChatPage` derives generating state from `preparing`, `thinking`, `searching`, or `streaming`; while generating it sends `stop()` and disables draft/session mutation. `preparing` is an internal live phase, not a third visible composer state: the action always changes directly between Send and Stop.
- New chat clears the page-owned text, draft previews, notices, and unread affordance in the same render turn that `startNewSession()` publishes an empty transcript. It must not await settings/profile refresh or asynchronous draft disposal before the visible conversation changes; a best-effort failure in either follow-up, or in the drawer refresh, keeps the empty page rather than showing generic request-error copy.
- The top toolbar owns one combined model/effort selector whose compact label is produced by `modelEffortLabel()`. Its popup exposes only model kinds from `ChatViewState.availableModelKinds` and three approved effort choices with 48vp targets; unconfigured models are hidden rather than disabled. The transcript body does not repeat the current session title/time; session naming remains a drawer concern.
- `applyViewState` is the only subscription path. It syncs `ChatMessageDataSource`, selection, request phase, typed message sources, and context-truncation notice from one `ChatViewState` snapshot.
- The composer accepts non-empty trimmed text or a draft with `0..4` normalized images. Gallery/camera cancellation is silent; a fifth image and invalid image have fixed local feedback.
- With no attachment or inline error, the composer is one compact 48vp interaction row inside a 64vp minimum surface. Attachment count/preview and errors expand it only when present; compacting chrome must not shrink the attachment/send/stop touch targets.
- Draft thumbnails use sandbox-relative normalized paths only. The page never receives picker URI, image bytes, or Data URL. On accepted send it clears its display draft; on rejection/failure it reloads `runtime.listDraftAttachments()` so ownership restored by the orchestrator is visible again.
- Sent user rows render `attachmentsForMessage(viewState.messageAttachments, message.id)` from sandbox-relative thumbnail paths. A 1–4 image grid stays above the optional text bubble; an image-only message must not create an empty colored text bubble. Composer and sent-message thumbnails are separate projections even when they reference the same finalized files.
- `LazyForEach` uses `ChatMessageDataSource`; `message.id` remains domain identity while the render key carries the API-24 presentation revision. A streaming delta updates only the last row (`onDataChange`) and receives a new key so the changed object is rebound, but that active row must remain a lightweight `Text` surface.
- `MarkdownMessage` uses `markdownRenderPlan`: sanitized plain text while streaming and exactly one full `CJMarkdown` parse after completion. HTML, images, LaTex, audio/video, and other unsafe Markdown plugins remain disabled.
- A completed assistant answer may opt into a separate `AssistantImageAttachment` only with standard `![alt](https://...)` Markdown. The application extracts at most four unique, typed direct HTTPS PNG/JPEG/WebP path resources after terminal completion; streaming text never fetches or renders them. The extension check is a syntactic safety gate, not a proof of remote `Content-Type` or a cache contract.
- A Markdown image URL that is a webpage, social post, `http`, local/literal host, fragment, `data:`, `file:`, or another unsupported value is not an attachment. Preserve a safe HTTP(S) target as an ordinary Markdown link, otherwise reduce it to plain alt text; pages never infer a bitmap from an arbitrary link.
- The message list stays top-anchored and does not use `stackFromEnd` or `maintainVisibleContentPosition`. `shouldAutoScroll()` returns true only for an explicit send or appended row; a `last`-row delta and the terminal renderer swap grow/reformat in place without a competing programmatic scroll.
- `SearchSources` renders `searchSourceDisplayItems`, not raw source records. Sources are projected by assistant `messageId`, so restored history displays only citations belonging to that reply.
- Clipboard/browser calls go through `ChatPlatformAdapter`; every source and Markdown link is revalidated at the final open boundary.
- Icon-only controls use bounded ArkUI `Row`/`Stack`/`Ellipse` geometry inside their 48vp buttons. Do not use Unicode glyphs or unbounded bare `Path` coordinates: device font fallback and API-24 path space can collapse icons or draw outside the control.

### 4. Validation & Error Matrix

| Condition | Required UI behavior |
| --- | --- |
| missing injected runtime | show fixed generic recovery state; do not construct container locally |
| empty text and no draft image | leave send disabled/no-op |
| active generation | send button means stop; picker, new session, rename, and delete are unavailable |
| new chat is pressed while idle | immediately clear transcript and page-owned composer projection, then do any bootstrap work in the background | no stale old draft or attachment strip remains while the new session is opening |
| Send is accepted while settings/RDB/Relay work is pending | the same render turn shows the Stop icon and `停止生成` accessibility label | no `正在点击`/loading action is exposed between Send and Stop |
| first Stop tap just after Send | the local assistant becomes cancelled and the composer leaves its live state | no relay/network wait is exposed in the UI |
| model or effort changes | combined toolbar label updates from the typed selection; no raw model ID appears |
| existing conversation opens | messages begin directly below the toolbar/context notice; no duplicate title/date banner consumes transcript height |
| picker cancelled | preserve draft and show no error toast |
| fourth image already present | do not launch/accept another image; show limit message |
| normalization or send-turn persistence fails | show safe error; restore/reload existing normalized draft when applicable |
| send succeeds with images | clear the composer strip and keep the same images visible in the user message row |
| reopen a persisted image session | resolve thumbnail file URIs again from `context.filesDir`; no blank placeholder |
| assistant emits direct-image Markdown before terminal completion | retain it as lightweight text/link; no `Image` component or remote load starts |
| completed assistant emits a validated direct HTTPS bitmap path | render its typed attachment outside `CJMarkdown`; remove only that first owned Markdown token |
| duplicate or fifth direct-image token | leave it as a normal link/text; do not silently discard response content |
| malformed, `file:`, `data:`, or `javascript:` source | reject open and show fixed toast |
| reader has scrolled away from bottom | increment unread affordance; do not force-scroll on delta |

### 5. Good / Base / Bad

- Good: `messageRow` passes `sourcesForMessage(this.messageSources, message.id)` into `SearchSources` and delegates opening to `ChatPlatformAdapter`.
- Good: `AttachmentStrip` gets display-only `AttachmentPreviewItem` values and reports an id through `onRemove`.
- Good: header, image, send, stop, and chevron icons share rounded 2vp strokes and remain visually centered at the largest system font scale.
- Good: keep the header quiet with drawer + combined model/effort + new-chat, and spend the reclaimed height on transcript content.
- Good: on API-24, let live text replace only the lightweight final row while its first-line Y coordinate remains fixed; create native Markdown once when the answer is terminal.
- Base: suggestion cards update only `this.draft`; they never call `send` or a network API.
- Bad: `ForEach(messages, ...)` without stable message identity, rebuilding `CJMarkdown` for every delta, combining bottom stacking/visible-position maintenance with repeated auto-scroll, rendering raw Markdown HTML, or holding base64/picker URIs in `@State`.

### 6. Tests Required

- Extend `ChatUiContractCases.ets` for fill-only suggestions, combined model/effort labels, safe status labels, Markdown safety/terminal parsing, terminal-only direct-image attachment extraction, page/social-link fallback, URL rejection, 500-row last-item updates, scroll pin/unread policy, source filtering, and safe source opening.
- Include the two-state composer policy: every live phase uses Stop, duplicate Send rejection while Stop is visible is silent, and the first Stop tap finishes locally before a delayed relay cancellation response.
- Extend `ChatOrchestratorContractCases.ets` for one-active-run behavior, restart/stop, source persistence/reopen, four-image current-message encoding, and persistence-failure draft restoration.
- Perform an emulator UI smoke for launch, drawer, send/stop, settings route, and `uitest dumpLayout`. A physical-device pass additionally covers picker/camera, dark mode, largest font, reduced motion, and screen-reader order.
- The physical-device picker pass captures three states: selected draft preview (`1 / 4`), sent user-row thumbnail plus in-place assistant reply, and the same thumbnail after leaving and reopening the session.

### 7. Wrong vs Correct

```ts
// Wrong: discard a visible image when persistence rejects the turn.
const accepted = await runtime.send(input);
if (!accepted) this.draftAttachments = [];

// Correct: application restores ownership; page re-reads the draft.
const accepted = await runtime.send(input);
if (accepted) this.draftAttachments = [];
else this.draftAttachments = runtime.listDraftAttachments();
```

## Visual and Accessibility Rules

- Read colors, spacing, radius, type, motion, and control sizes from `DesignTokens.ets`; do not introduce page-local palette literals except component default props that mirror the token palette.
- Use `scaledTextSize` for text, allow layout to grow, and cap decorative text with `maxFontScale(2)` only where the layout needs an explicit bound. Do not make a control shorter than `TangbaoTokens.control.minimumTouchTarget` (48vp) unless it is a documented compact action (40vp).
- Every icon-only action and every actionable source must have an accessible Chinese label. Keep the reading order: reply/status, source list, then reply actions.
- The sugar-wrapper ribbon appears only for the active assistant response. With reduced motion, render its static accent instead of an animation.
