# Research: real chat-state UI rebuild boundary

- Query: Trace the implementation of the rejected real-dialogue UI shown in `/var/folders/fb/mvdcfcws0jz4hffbdntzj1fc0000gn/T/codex-clipboard-a6e69b29-4770-426e-9c0c-25abf789de7f.png`, audit current dirty diffs without disturbing concurrent work, and define a minimal, production-quality rebuild plan.
- Scope: internal
- Date: 2026-07-20

## Findings

### Non-negotiable product decision

The user rejected the whole real-dialogue area, not an isolated visual defect. The implementation direction is therefore a **recomposition of the transcript states**, not a small palette/radius touch-up:

1. Remove the assistant's large outlined card, its empty-card failure treatment, and the active-response sugar-wrapper light ribbon.
2. Keep user messages compact, right aligned, and width-bounded; a one-character message such as `?` must read as a small message, not as a large decorative disc.
3. Render `preparing` / `thinking` / `searching` / `streaming` as one restrained inline status row, then let streaming Markdown flow directly below it. No large status box.
4. Render terminal failure as safe typed copy plus a small contextual operation, not as a blank assistant card containing two large buttons.
5. Put copy / regenerate / retry / details in a quiet text-action row with documented touch targets, but no surrounding operation-card chrome.
6. Keep the composer geometry stable before and during generation. The action affordance may change glyph/color/state, but must not widen from an arrow into a large red “停止” button or move the text field.

The approved `design/tangbao-ui-redesign/tangbao-mobile-redesign-board.png` is an empty-home/drawer reference; it does not define a transcript. Its low-saturation palette, 8vp rhythm, light surface treatment, and compact controls are appropriate inputs, but its empty-state card grammar must not be copied into answers, failures, or stream status.

### Files found

| Path | Description |
| --- | --- |
| `entry/src/main/ets/pages/ChatPage.ets` | Composition root for transcript rows, typed request state, compact user bubbles, and the send/stop composer. |
| `entry/src/main/ets/components/chat/MarkdownMessage.ets` | Assistant Markdown, active status, retry/copy/details controls, and the unconditional outlined assistant container causing the main failure/generation card problem. |
| `entry/src/main/ets/components/common/SugarWrapperRibbon.ets` | Current active-response animated/static light-ribbon implementation. |
| `entry/src/main/ets/application/chat/ChatUiContracts.ets` | Pure safe status/error/retry presentation policy used by the page and tests. |
| `entry/src/main/ets/application/chat/ChatOrchestrator.ets` | Typed active-run, failure/retry, and page snapshot owner; intentionally outside the visual edit boundary. |
| `entry/src/ohosTest/ets/test/ChatUiContractCases.ets` | Deterministic UI-presentation contract suite for status copy, safe failures, and retryability. |
| `entry/src/main/ets/design/DesignTokens.ets` | Existing semantic palette, spacing, radius, type, motion, and 48/40vp control tokens; no global-token change is needed. |
| `design/tangbao-ui-redesign/tangbao-mobile-redesign-board.png` | Approved empty-home/drawer board; used for visual vocabulary only, not a transcript state template. |

### Screenshot-to-source mapping

| Screenshot symptom | Current source | Why it occurs |
| --- | --- | --- |
| Large purple `?` and `你好` right bubbles | `entry/src/main/ets/pages/ChatPage.ets:579-594` | The user branch gives every text message `space.md` padding and `radius.card`, but has no content-width boundary or compact message-specific geometry. A one-character turn becomes a conspicuous rounded block. |
| Blank, full-width failure card with `重试` / `详情` | `entry/src/main/ets/components/chat/MarkdownMessage.ets:105-154` | Failed assistant placeholders have no Markdown text but satisfy `canRestartMessage`; their actions are rendered inside an unconditional full-width, padded, white, 1vp outlined container. |
| “准备中” inside a large outlined generation card and purple light band | `MarkdownMessage.ets:76-103`, `MarkdownMessage.ets:149-154`, `entry/src/main/ets/components/common/SugarWrapperRibbon.ets:31-59` | Active responses always prepend the ribbon and status, and the same unconditional assistant-card container wraps the otherwise tiny state. |
| Composer jumps to a wide red `停止` control | `ChatPage.ets:652-738`, especially `705-728` | The send control changes from `48vp` to `64vp`, switches from arrow to the word “停止”, and changes color while the stream is active. |

### Current state and error ownership that must remain intact

- `ChatPage` remains the only `ChatOrchestrator` subscriber and the only page that combines the typed `ChatViewState` with visual-local state (`ChatPage.ets:69-153`). The rebuild is presentation-only: no repository, raw stream, credential, or media ownership may move into a message component.
- `ChatPage.applyViewState` already maps only typed request failures/interruption through `chatErrorMessage` (`ChatPage.ets:129-153`); `chatErrorMessage` deliberately maps safe `AppError.kind` / safe code and never provider bodies (`ChatUiContracts.ets:286-323`). Failure text shown in the transcript must consume this existing safe string, not `AppError.message` or a transport exception.
- A failed assistant is the final assistant row only while the current request is failed (`ChatOrchestrator.ets:932-942`). `ChatPage`'s `latestFailureRetryable` and `MarkdownMessage.retryableFailure` preserve the corresponding retry guard, and `canRestartMessage` rejects non-retryable failures while keeping completed/cancelled/interrupted regeneration valid (`ChatPage.ets:139-142`, `ChatUiContracts.ets:273-278`, `MarkdownMessage.ets:20`, `105-125`).
- `generationStatus` supplies the four permitted user-facing live labels (`ChatUiContracts.ets:111-124`); the status display must continue to use it, so internal reasoning is not exposed.
- Composer ownership remains unchanged: image drafts are normalized metadata only, active generation disables media/session mutation, and `sendOrStop` delegates `stop()` / `send()` to the orchestrator (`ChatPage.ets:195-260`, `334-369`, `652-738`).
- Markdown remains safe-text-only and uses the existing incremental/final render plan; the redesign must retain the constrained plugin configuration and platform callback boundaries (`MarkdownMessage.ets:27-73`, `88-103`).

### Required visual composition

#### User turn

- Keep the existing right-aligned `Row` / `Blank` flow, but replace the generic card treatment with a message bubble: horizontal padding about 12vp, vertical padding about 8–10vp, a compact message radius, and a maximum content width around 72–76% of the transcript width.
- Retain the current `body` typography, 24vp line height, white foreground, natural wrapping, and `maxFontScale(2)`. Do not impose a fixed/minimum bubble size; the message is not an action target.

#### Assistant answer and actions

- `MarkdownMessage` should become a transparent, full-width content column with no unconditional background, border, `card` padding, or rounded card. Markdown begins on the page background; headings/code/lists retain the safe renderer.
- For completed text, show a small, separated, transparent action row: `复制`, `重新生成`, `详情`. Each can keep a 40vp documented compact target and accessibility label, but must have no lavender filled-chip background and no enclosing card.
- The token/model detail disclosure remains component-local (`detailsVisible`) and appears as subdued caption text below the action row. It remains tied to persisted answer data through `answerDetails`.

#### Generating response

- Delete the `SugarWrapperRibbon` import and its render call from `MarkdownMessage`; do not alter request state or motion policy to do so. `SugarWrapperRibbon.ets` itself need not be edited or deleted for this rebuild.
- When `isActive`, render one compact row before the Markdown: a small non-semantic dot/static accent plus `activeStatus`. When the assistant has received text, Markdown follows directly; when it has not, this row is the entire assistant placeholder. Do not render a second “正在生成” label.
- Keep `generationStatus` and the `reducedMotion` contract. The replacement status needs no animation, so reduced-motion is automatically respected.

#### Failed or interrupted response

- Pass the already-safe current failure string from `ChatPage` to the matching latest assistant renderer only. Render it as a small muted/accent text row; if partial assistant text exists, place the failure row after that text.
- A retryable failure gets a small transparent `重试` action. A configuration/authentication failure should provide an equally small `去设置` action wired only to the existing `currentRoute = 'settings'` route; other non-retryable failures retain their safe recovery copy without inventing an unavailable action.
- `详情` is answer metadata, not failure recovery. Do not show it as the sole content of an empty failed answer.

#### Stable composer

- Preserve one persistent composer panel, its attachment strip, effort selection, image-count semantics, draft text field, and 48vp primary action target.
- Make send and stop the same 48vp footprint. Use an accessible square/stop glyph (or another complete centered glyph), not a `64vp` textual “停止” label. The `TextArea` width, top effort row, attachment region, and border/padding must not reflow when `isGenerating()` changes.
- Keep stop visually distinct through the existing semantic accent color only; do not turn generation into a visually dominant warning state.

### Dirty-diff audit and concurrent-work protection

Git reports all UI files below as already modified. Ownership cannot be proven from Git, so this identifies behavior that the visual rebuild must preserve rather than author attribution.

| File | Current dirty work to preserve | Rebuild treatment |
| --- | --- | --- |
| `entry/src/main/ets/pages/ChatPage.ets` | Replaced `genericErrorVisible` / `genericChatError` with safe typed `errorMessage` / `chatErrorMessage`; added `latestFailureRetryable`; preserves media/send failure handling; introduced glyph-centering helper and board-driven header/empty/composer visual work. | Preserve the safe error assignments, retryability propagation, subscriber/actions/media boundaries, and centered glyph helper. Rework only `messageRow`, the active-failure prop wiring, and composer presentation. Do not revert the current typed-error refactor. |
| `entry/src/main/ets/components/chat/MarkdownMessage.ets` | Added `retryableFailure` and routes it into `canRestartMessage`. | Preserve the prop and both `canRestartMessage` calls while replacing the container/status/action builders. This is the primary transcript rebuild file. |
| `entry/src/main/ets/application/chat/ChatUiContracts.ets` | Added typed suggestion/drawer projections, local session grouping/filtering, safe per-kind `chatErrorMessage`, and retry-aware `canRestartMessage`. | Preserve all of it. Add a pure failure-action helper only if the implementation needs deterministic `retry` vs `settings` policy; do not change `ChatViewState`, the orchestrator, entities, persistence, or raw error mapping. |
| `entry/src/ohosTest/ets/test/ChatUiContractCases.ets` | Added card/drawer checks, safe typed-error copy assertions, and retryability coverage. | Preserve existing cases; extend only for any new pure failure-action helper. Use device/emulator smoke for ArkUI geometry. |
| `entry/src/main/ets/application/chat/ChatOrchestrator.ets` | Current concurrent error and retry lifecycle work includes `currentFailureFor`, `AppError.retryable`, and terminal-state persistence. | Out of visual scope. Do not edit or revert it. |
| `entry/src/main/ets/components/common/SugarWrapperRibbon.ets` | Tracked presentational component; currently clean. | Leave its file untouched. Remove only its use from `MarkdownMessage`, as the user explicitly rejected the ribbon in real dialogue. |

### Smallest safe edit set

1. `entry/src/main/ets/pages/ChatPage.ets`
   - Replace generic user-card styling in `messageRow` with compact, width-bounded bubble styling.
   - Pass the safe `failureMessage` (and, if implemented, an explicit presentation-only settings action) only to the active failed/interrupted assistant row.
   - Stabilize composer send/stop geometry at 48vp; keep all commands, media, effort, and subscription code unchanged.

2. `entry/src/main/ets/components/chat/MarkdownMessage.ets`
   - Remove the sugar ribbon usage and outer assistant-card chrome.
   - Introduce the transparent answer, one-line live status, inline safe failure, and quiet action-row composition while preserving safe Markdown and retryability.

3. `entry/src/main/ets/application/chat/ChatUiContracts.ets` — conditional
   - Change only if adding an exported, pure `chatErrorAction(error)` prevents `ChatPage` from duplicating error-kind recovery policy. It should return a closed presentation value such as `retry | settings | none` and reuse `AppError.retryable`; it must not expose raw error text.

4. `entry/src/ohosTest/ets/test/ChatUiContractCases.ets`
   - Add deterministic assertions only for a new failure-action helper. Keep the existing safe-copy and retryability assertions.

`SugarWrapperRibbon.ets`, `ChatOrchestrator.ets`, domain entities, persistence, transport, `DesignTokens.ets`, and `SessionDrawer.ets` are not required for the rebuild. Avoid global token changes: they would unintentionally alter onboarding/settings and are unnecessary for this state-specific correction.

### Test and acceptance points

Automated:

- Keep `verifySafeTypedChatErrorMessages`: raw provider markers must never enter visible copy, cancelled remains silent, and retryability gates retry (`ChatUiContractCases.ets:177-203`).
- If `chatErrorAction` is added, test retryable network/timeout → `retry`, authentication/preflight configuration → `settings`, and non-remediable non-retryable error → `none`; test no provider text crosses the helper boundary.
- Run `git diff --check` for the four edit-set files, `./scripts/build-macos.sh domainTests`, and `./scripts/build-macos.sh all` (or the documented Windows equivalents).

Visual/device smoke (must be actual ArkUI render, not inferred from Node cases):

1. Send `?`, `你好`, a multi-line Chinese message, and a long mixed Markdown turn: right bubbles remain compact, maximum-width bounded, and large-font layout does not clip.
2. Force each active phase: `准备中`, `正在思考`, `正在搜索网络`, `正在生成` appears as one line only; no ribbon, outlined card, duplicate label, or empty status panel.
3. Force retryable failure with empty and partial assistant text: readable safe copy plus a small `重试`; no blank outlined card.
4. Force authentication/preflight configuration failure: safe copy, no raw provider text, and small `去设置` reaches the existing Settings route if that optional action is implemented.
5. Check completed answer actions and expanded details: compact/transparent action treatment, 40vp action targets, readable screen-reader order, safe Markdown/link behavior unchanged.
6. Toggle from idle to generation and back with an attachment draft: composer text-field width and panel position remain fixed; image/session actions are still disabled during generation; 48vp stop invokes the existing `stop()` path.
7. Repeat on dark mode, largest font, and reduced motion; obtain emulator `uitest dumpLayout`, then run the nova 14 pass required by the frontend quality spec.

## External references

- No external document was required. Platform/build targets are already fixed in task artifacts: DevEco Studio 6.1.1 Release, HarmonyOS SDK API 24 target/compile with API 23 compatibility (`design.md` §2 and `README.md` toolchain documentation).

## Related specs

- `.trellis/spec/frontend/index.md`
- `.trellis/spec/frontend/component-guidelines.md`
- `.trellis/spec/frontend/directory-structure.md`
- `.trellis/spec/frontend/state-management.md`
- `.trellis/spec/frontend/type-safety.md`
- `.trellis/spec/frontend/quality-guidelines.md`
- `.trellis/tasks/07-19-harmony-ai-chatbot/prd.md` R1/R2/R4/R5
- `.trellis/tasks/07-19-harmony-ai-chatbot/design.md`

## Caveats / Not Found

- The approved board has no approved real-dialogue-state mock, so it cannot validate transcript spacing by itself. The supplied device screenshot is the evidence for the rejected state; an emulator/nova 14 screenshot gate is required after implementation.
- Git dirty state identifies files that must be preserved but cannot identify who authored a change. No clean/reset/stage/checkout action is safe in this shared worktree.
- The existing design spec says the sugar-wrapper ribbon appears only on the active assistant response. The user has now explicitly rejected it for real dialogue; the implementation owner should record that visual decision through the project spec-update workflow after the visual check, rather than silently retaining a contradictory rule.
