# Research: Harmony chat UI redesign implementation boundary

- Query: Identify the current HarmonyOS chat UI implementation boundary, preserve concurrent work, compare the Terra redesign board, and define the smallest safe implementation/test scope. The explicit visual exception is: **do not render a left-side icon for any session item in the drawer**.
- Scope: internal
- Date: 2026-07-20

## Findings

### Task and spec constraints

- The active task is `.trellis/tasks/07-19-harmony-ai-chatbot` (session fallback source). It is in the established chat UI/session-management phase: header, drawer, new chat, model/effort selectors, fill-only empty-state suggestions, composer, and recent-session ordering are required by `prd.md` R4/R6/R9 and `implement.md` G1-G3.
- `design.md` establishes `ChatPage` as the composition root and says pages consume typed `ChatViewState`/`ChatSession` projections, never database rows, credentials, raw responses, picker URIs, or Data URLs (design.md §§3.1, 6.1, 11.1).
- The applicable frontend contract makes `ChatPage` the sole subscriber to the injected `ChatOrchestrator`; visual-only state stays in the page/component and request/session lifecycle stays in the orchestrator (`.trellis/spec/frontend/index.md:18-26`, `state-management.md:32-40`).
- Visual code must use semantic `DesignTokens.ets`, preserve 48vp primary targets, scaled text, accessible labels, stable `LazyForEach` identity, and the existing safe error mapping (`component-guidelines.md:65-74`, `quality-guidelines.md:62-70`).

### Files found

| File | Description |
| --- | --- |
| `design/tangbao-ui-redesign/tangbao-mobile-redesign-board.svg` and `.png` | Approved visual reference: standard header, 2×2 suggestion cards, subdued inline error/composer, search/grouped drawer, account/settings footer. |
| `entry/src/main/ets/pages/ChatPage.ets` | Current page composition root: header, empty state, transcript, typed error banner, media controls, effort selector, composer, and drawer wiring. |
| `entry/src/main/ets/components/chat/SessionDrawer.ets` | Current modal drawer: create/open/rename/delete/settings and local title/time rows. |
| `entry/src/main/ets/application/chat/ChatUiContracts.ets` | Shared pure presentation policy: suggestions, labels, session sorting, safe typed error copy, source projection, and list behavior. |
| `entry/src/main/ets/application/chat/ChatOrchestrator.ets` | Typed page service; owns subscriptions, local draft media, selection, session commands, and lifecycle serialization. |
| `entry/src/main/ets/domain/chat/ChatEntities.ets` | `ChatSession` has only `id`, `title`, `modelKind`, `createdAt`, and `updatedAt`. |
| `entry/src/main/ets/domain/ports/ChatPorts.ets` and `infrastructure/persistence/RelationalChatRepository.ets` | Repository returns sessions ordered by `updated_at`; no session-preview/list-summary projection exists. |
| `entry/src/ohosTest/ets/test/ChatUiContractCases.ets` | Pure UI contract manifest registered by `scripts/run-domain-contract-tests.mjs`. |
| `scripts/build.ps1` | Existing Windows DevEco build/test entry point. |
| `scripts/build-macos.sh` | macOS DevEco build/test helper present as an untracked concurrent-work file at the snapshot time. |

### Current UI ownership and data dependencies

- `ChatPage` subscribes once in `aboutToAppear`, applies the complete `ChatViewState` snapshot, and refreshes session data only through `runtime.listSessions()` (`ChatPage.ets:71-83`, `108-131`, `241-247`). It must remain the only subscriber.
- Header state is page-local (`drawerVisible`, selected model/effort); model changes call `ChatOrchestrator.selectModel` rather than manipulating session persistence (`ChatPage.ets:49-63`, `295-309`, `465-503`).
- The empty state currently uses the four fixed `CHAT_SUGGESTIONS` strings and only assigns `draft`; it does not send a request (`ChatPage.ets:390-416`, `ChatUiContracts.ets:7-13`). This fill-only behavior is an explicit contract test (`ChatUiContractCases.ets:43-50`).
- The typed safe error message is current page state. It is set from `next.request.error`, fallback errors, attachment failures, and failed sends, then displayed inline above the composer (`ChatPage.ets:57`, `96-101`, `108-121`, `228-239`, `311-346`, `553-560`). `chatErrorMessage` maps only `AppError.kind`/safe code and never provider text (`ChatUiContracts.ets:171-210`).
- The bottom composer already obtains normalized thumbnail metadata from the orchestrator, blocks picker/session mutation during generation, supports up to four attachments, selects effort, and uses send/stop (`ChatPage.ets:174-239`, `311-347`, `562-623`). It must not receive image bytes, Data URLs, or picker URIs.
- `SessionDrawer` receives `Array<ChatSession>`, current ID, visual props, and callbacks. It currently renders a title button followed by time/rename/delete; there is **already no session-item icon** (`SessionDrawer.ets:7-24`, `132-202`).
- The drawer's source is `ChatOrchestrator.listSessions`, which reads sorted session records; `ChatSession` does not contain a last-message preview/snippet (`ChatOrchestrator.ets:283-289`, `ChatEntities.ets:8-15`, `RelationalChatRepository.ets:50-52`).

### Concurrent-work protection snapshot

- At the research snapshot, the worktree had broad concurrent changes across app, infrastructure, specs, tests, and documentation. Do not clean, revert, stage, or overwrite any of them.
- `entry/src/main/ets/pages/ChatPage.ets` itself has a pre-existing uncommitted typed-error refactor: `genericErrorVisible` was replaced with `errorMessage`, and `genericChatError` with `chatErrorMessage`; it changes 14 added / 13 removed lines in this file. This must be preserved verbatim and visually integrated, not reimplemented or reverted.
- `ChatUiContracts.ets` and `ChatOrchestrator.ets` also have pre-existing uncommitted changes at the snapshot (40 added / 2 removed and 99 added / 57 removed respectively). Treat their typed error/search/media behavior as owned concurrent work unless the responsible worker explicitly coordinates a change.
- `scripts/build-macos.sh`, the `design/` directory, `docs/release/NOVA14_ACCEPTANCE_CHECKLIST.md`, and `AsyncFileCopyPolicy.ets` were untracked at the snapshot; they cannot be attributed safely and are out of the UI redesign edit set.

### Comparison with the Terra board

The design board can be implemented without changing network, persistence, credential, request-state, or attachment contracts:

1. Replace the three textual top actions with compact hamburger / centered model-selector / plus actions while retaining the existing callback paths.
2. Replace full-width string suggestion buttons with a 2×2 card grid: title, helper text, and a small local decorative glyph. Keep the existing four prompts and fill-only interaction.
3. Put the fixed typed error banner inside the composer surface, ahead of the controls, with an optional dismiss affordance that only clears local `errorMessage`; do not alter the typed mapping or request state.
4. Recompose existing attachment, effort, media action, text, and send/stop controls into the single bordered composer panel shown by the board. Preserve existing 4-image limits and stop state.
5. Add drawer-local title search, temporal grouping, selected-row accent, and a static local-data/settings footer. Search is local `@State` over the already supplied session list; it requires no repository/API change.
6. **Do not add any per-session left icon.** Each session row's first/only content column begins with title and optional safe metadata; do not introduce `Image`, `SymbolGlyph`, an icon builder, or a leading icon placeholder in the `ForEach` row. The board's example icons are explicitly excluded.

The board includes example conversation summaries and a “免费版” account label. Neither has a valid production data source: `ChatSession` lacks preview text, and the product is single-user with no plan/account model. The safe minimal implementation is title + real update time only, plus a static “个人空间 / 本地数据仅存此设备” footer and the real Settings action. Do not fabricate previews or a subscription tier. Exact dynamic previews would require a separate, non-minimal typed application/repository summary projection and persistence/query tests.

### Recommended minimum implementation split

**Modify only these four files for the visual-only redesign:**

1. `entry/src/main/ets/pages/ChatPage.ets`
   - Preserve lines 71-357 (subscription, orchestrator actions, media ownership, and all typed-error assignments).
   - Split presentation only into private builders: `headerBar`, `emptyChatHero`, `suggestionCards` + `suggestionCard`, `inlineComposerError`, and `composerPanel`/`composerActions`.
   - Keep `messageRow` and transcript behavior untouched. Reuse `attachmentPreviews`, `effortSelector`, `sendOrStop`, and `chatErrorMessage`; do not add page-side request/session data access.
   - Decorative header/suggestion glyphs are page-local builders because they have one visual caller; they must be accessible through the parent card/action label and must not alter input semantics.

2. `entry/src/main/ets/components/chat/SessionDrawer.ets`
   - Add only visual-local `@State searchQuery` and private helpers/builders: `matchingSessions`, `relativeDayLabel`, `sessionSection`, `sessionRow`, and `drawerFooter`.
   - Keep the existing callback signatures and idle-only `managementEnabled` gate. Filter only by `session.title`; do not query messages, a repository, or `ChatOrchestrator` from the component.
   - Preserve the current title/time row structure but remove no existing data and add no leading per-session icon. The selected state is background/accent-edge/text only.

3. `entry/src/main/ets/application/chat/ChatUiContracts.ets`
   - Upgrade the existing suggestion constant to a typed presentation record (`prompt`, `title`, `detail`, `kind`) so the four cards have one source of truth while their `prompt` remains the exact fill value.
   - Add pure session title-filter/day-group helpers only if `SessionDrawer` would otherwise duplicate logic. Inject/reference a `now` argument in any date grouping helper so tests are deterministic. Do not change `ChatViewState`, `ChatOrchestrator`, domain entities, or persistence.
   - Keep `chatErrorMessage` exactly intact and keep `sortedSessions` as the single ordering policy.

4. `entry/src/ohosTest/ets/test/ChatUiContractCases.ets`
   - Update the existing suggestion test to prove exactly four cards retain the current four prompts and fill-only behavior.
   - Extend the drawer test to prove recent order, title-only local filtering, deterministic Today/Yesterday/Earlier grouping, and selected session identity remain stable.
   - Add a presentation policy assertion that drawer rows have no icon field/leading slot (for example, a typed `DrawerSessionRow` projection deliberately contains only session/title/time/selected metadata). Follow with an emulator layout smoke to verify no decorative session icon was accidentally rendered.
   - Retain `verifySafeTypedChatErrorMessages`; add visual/error-layout coverage without changing its safe copy semantics.

`DesignTokens.ets` is intentionally not in the minimal set: its semantic light palette/8-point spacing already supports the board. Adjust it only if a final visual review demonstrates a global token mismatch, because global token edits affect onboarding/settings too. Do not create new page components merely to move one-use builders; `ChatPage` remains the specified composition root and `SessionDrawer` already owns the drawer boundary.

### Validation commands

Use the helpers with a configured DevEco Studio 6.1.1/API 24 installation; do not fall back to the global legacy OHPM.

```bash
# macOS: first verify the local helper itself, then run UI contract cases + ohosTest compile.
bash -n scripts/build-macos.sh
./scripts/build-macos.sh domainTests
./scripts/build-macos.sh all
./scripts/build-macos.sh device-status

# Optional device smoke after selecting a locally signed HAP and target explicitly.
./scripts/build-macos.sh --target '<HDC target>' --hap '<signed-debug.hap>' install
./scripts/build-macos.sh --target '<HDC target>' start

# Focused diff hygiene for the UI-owned files.
git diff --check -- entry/src/main/ets/pages/ChatPage.ets entry/src/main/ets/components/chat/SessionDrawer.ets entry/src/main/ets/application/chat/ChatUiContracts.ets entry/src/ohosTest/ets/test/ChatUiContractCases.ets
```

```powershell
# Windows equivalent.
.\scripts\build.ps1 -Task domainTests -DevEcoStudioHome '<DevEcoStudio>'
.\scripts\build.ps1 -Task all -DevEcoStudioHome '<DevEcoStudio>'
```

Manual/emulator acceptance must include: empty state card fills only; typed error remains safe and inline; 48vp primary header/composer targets; generation locks media/session actions; drawer search/grouping/selected state; no left-side session icons; largest font; reduced motion; and `uitest dumpLayout` after launch. A real nova 14 pass remains required for picker/camera, font/system setting, and accessibility ordering.

## External references

- No external documentation was needed. Platform/version requirements are already fixed internally: DevEco Studio 6.1.1 Release, HarmonyOS SDK API 24 compile/target, API 23 compatibility (`design.md` §2; `README.md` toolchain section).

## Related specs

- `.trellis/spec/frontend/index.md`
- `.trellis/spec/frontend/component-guidelines.md`
- `.trellis/spec/frontend/directory-structure.md`
- `.trellis/spec/frontend/state-management.md`
- `.trellis/spec/frontend/type-safety.md`
- `.trellis/spec/frontend/quality-guidelines.md`
- `.trellis/spec/guides/code-reuse-thinking-guide.md`
- `.trellis/spec/guides/cross-layer-thinking-guide.md`

## Caveats / Not Found

- Current worktree ownership cannot be inferred from Git alone. The dirty/untracked snapshot identifies files that must be preserved, not their author.
- No `ChatSession` preview text, account identity, plan/tier, or session-icon data exists. Adding any of those is a scope expansion across domain/application/persistence and is not justified by the PRD's required title/time drawer list.
- The macOS helper is currently untracked concurrent work. Its commands are runnable in the workspace but must not be edited or assumed committed by the UI implementation worker.
