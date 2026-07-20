# Frontend Quality Guidelines

## Scenario: ArkUI UI Contracts, Build Gate, and Device Smoke

### 1. Scope / Trigger

Apply before merging an ArkUI component/page change, a view projection change, a visual token change, or a HarmonyOS platform integration exposed to UI. The UI is validated by fast contract cases first, then actual HAP compilation and a simulator/device smoke appropriate to the risk.

### 2. Signatures

```powershell
scripts/build.ps1 -Task domainTests
scripts/build.ps1 -Task all
```

`domainTests` runs Node contract cases and compiles the `entry_test` feature module under `entry@ohosTest`. The Hypium runner includes chat UI/orchestrator cases plus platform security, persistence, picker staging, and native no-EXIF ImageKit smoke suites.

### 3. Contracts

- Each new visible state has a deterministic typed input and an assertion point. Do not test text only when state ownership or safe behavior is the risk.
- `ChatUiContractCases.ets` owns pure UI policy: local suggestions, labels, Markdown rendering plan, stable data-source updates, scroll policy, source display, URL safety, and media feedback.
- `ChatOrchestratorContractCases.ets` owns lifecycle-facing UI contracts: one active run, state publication, stop/retry/restart, history reopen, media restore, search fallback, and source persistence.
- API-24 platform smoke tests are isolated: temporary RDB/database/file records and temporary Asset Store/Preferences values are cleaned in `finally`. They do not use real credentials or network requests.
- A clean app package plus an emulator launch/`uitest dumpLayout` smoke is required for UI/platform wiring. A physical nova 14 pass is required before release for hardware/system preference behavior.

### 4. Validation & Error Matrix

| Change/risk | Required verification |
| --- | --- |
| pure label, URL, Markdown, source, or list policy | UI contract case |
| chat action, request phase, media ownership, search fallback | orchestrator contract case plus UI case if visible |
| secure form or configured state | configuration contract case and secret-leak audit |
| RDB/attachment behavior surfaced to UI | persistence contract and temporary platform persistence smoke |
| Kit/SDK/lifecycle wiring | `domainTests`, `all`, emulator launch and `uitest dumpLayout` |
| palette/font/motion/touch target | dark/light, large-font, reduced-motion manual smoke |

### 5. Good / Base / Bad

- Good: assert that a 500-message stream calls only `onDataChange` for the last stable message id.
- Good: assert unsafe/duplicate citations normalize to one safe source before a browser open is possible.
- Base: a copy-only wording update receives the focused UI case and a production compile.
- Bad: declare an emulator UI behavior verified by a Node-only test, test platform storage using the production database, or use a real API key in any fixture/log/screenshot.

### 6. Tests Required

1. Run `scripts/build.ps1 -Task domainTests` with a configured DevEco Studio home.
2. Run `scripts/build.ps1 -Task all` for clean install/dependency/build coverage.
3. On the API-24 emulator, install the unsigned test HAP/app as applicable, start `EntryAbility`, and obtain an unauthenticated `uitest dumpLayout`.
4. Before release, manually test nova 14 camera/gallery, four-image flow, drawer/session restore, Sol/Terra selection, dark mode, largest font, reduced motion, airplane/reconnect, background interruption, and accessible reading order.
5. Run a release security scan: no credential assignment, key/bearer value, request body, Data URL, or provider response body in artifact/log/diff.

### 7. Wrong vs Correct

```text
Wrong: "The Markdown unit test passed, so the ArkUI page is validated."

Correct: "The rendering policy test passed; the HAP compiled and the emulator
loaded the page. Device-only picker, accessibility, and system-setting behavior
remain a physical-device smoke requirement."
```

## Review Checklist

- [ ] One typed state owner; no page-level duplicate request reducer.
- [ ] Composer keeps image count at four or fewer and restores a draft after local send failure.
- [ ] Sources are message-scoped, normalized, and opened only through the safe platform adapter.
- [ ] Markdown is safe-text-only; streaming uses lightweight native text and terminal status performs one final Markdown parse.
- [ ] `LazyForEach` has a stable domain id, only the last presentation row is rebound, and real device snapshots show its first-line Y coordinate stays fixed while text grows.
- [ ] The list is top-anchored; `last`-row deltas and terminal renderer swaps do not invoke auto-scroll or compete with bottom/visible-position anchoring.
- [ ] 48vp primary targets, system font scale, dark palette, reduced motion, and labels are preserved.
- [ ] Sensitive drafts are local, survive only a temporary background/resume, clear on page/process exit, and never appear in persistence, commands, logs, screenshots, or test output.
