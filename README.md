# Tangbao

Tangbao is a single-user HarmonyOS phone application. This repository contains
the secure local foundation, onboarding/settings flow, typed Responses
streaming core, chat orchestration and UI, media flow, search fallback, and
release hardening generated and verified with the approved HarmonyOS
toolchain. The remaining release gate is a locally signed physical-device
acceptance run with real service credentials.

## Current product capability map

The current product contract, runtime boundaries, and verification gates are
kept in [docs/PRODUCT_CAPABILITIES.md](docs/PRODUCT_CAPABILITIES.md). The
source/commit grouping and maintenance plan are in
[docs/WORKSPACE_PLAN.md](docs/WORKSPACE_PLAN.md). These two documents are the
top-level map for the relay-backed release; `.trellis/spec/` remains the
detailed executable implementation contract.

## Phase B shell and Phase C domain contracts

- `@cangjie-tpc/markdown_hybrid` is pinned to `1.3.6` in `entry/oh-package.json5`.
  It is not loaded on the first screen; a later Markdown adapter owns its use.
  As a bytecode HAR, it requires the checked-in
  `buildOption.strictMode.useNormalizedOHMUrl: true` setting.
- `@lyb/media-preview` is deliberately not installed yet. Its API 23/24 gesture
  behavior has not been manually validated, so a native ArkUI preview will be
  the fallback in the image phase.
- The root shell defaults to onboarding while configuration is empty and offers
  non-networked placeholder onboarding, chat, and settings routes.
- Domain models, policies, ports, a single request-state reducer, and pure
  contract tests now define the Phase C boundary. They do not call HarmonyOS
  platform APIs or contain provider configuration or credentials.
- The local test runner and the on-device Hypium target execute the same
  exported domain-case manifest, so a case cannot silently pass in one runner
  while being omitted from the other.
- The initial release always uses the light palette while still following the
  system font-size scale reported by the Ability configuration. The API 23/24 SDK exposes no reliable reduced-motion
  configuration field, so the Settings placeholder supplies a local static
  ribbon preview switch until a supported system adapter is available.
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) records the actual runtime
  dependency. No Cube Chat source has been copied in this phase.

## Phase D secure configuration foundation

- API credentials are isolated in `@kit.AssetStoreKit` behind `ApiKeyVault`.
  The only supported identities are the fixed Sol and Terra model kinds; its
  `has` operation asks Asset Store for attributes only, while plaintext can be
  read only at the outbound-request boundary. The adapter never exposes an
  enumeration operation, uses update-then-add with a duplicate-race retry, and
  removes idempotently.
- Asset Store records use `DEVICE_FIRST_UNLOCKED` accessibility without
  `IS_PERSISTENT` or `STORE_PERSISTENT_DATA`. That persistent-after-uninstall
  mode cannot be provisioned by the local debug profile and would make saves
  fail. Normal Asset Store records remain queryable across routine process
  restarts and local overwrite installs; “Reset all configuration” explicitly
  removes the two aliases.
- `@kit.ArkData` Preferences contain only the canonical HTTPS service root,
  onboarding state, last selected model, per-model effort, and editable model
  ID/display name. Every write flushes the cached context-scoped Preferences
  instance. Credentials, request headers, raw provider messages, and base64
  content do not belong in that store.
- Startup creates an application container from `EntryAbility` and publishes
  only non-sensitive bootstrap state to UI storage. Pages do not receive Asset
  Store or Preferences instances.
- `scripts/run-domain-contract-tests.mjs` executes the same pure security,
  settings, and persistence cases as the on-device test manifest. The manifest
  includes API 24 emulator smoke cases using temporary Asset/Preferences and a
  deliberately partial v1 RDB store. The RDB case proves missing v1 objects
  are ensured without deleting an existing row, then round-trips a temporary
  session, message, attachment, source, and tool record; it verifies stream
  recovery plus delete/cleanup and removes its database and file in `finally`.
  These smoke cases are excluded from release UI.

## Phase E onboarding and settings

- Startup routes to onboarding unless a strict persisted HTTPS base URL and
  both fixed Asset Store aliases are present. The legacy onboarding flag is
  never sufficient on its own.
- Onboarding requires a successful, current, sanitized connection test for
  each model before credentials and metadata are saved. Terra is selected with
  `medium` effort after successful onboarding.
- Connection tests use a minimal non-streaming `/responses` request and expose
  only a stable success/failure category. Request bodies, response bodies,
  headers, and native error details never enter UI state or persistence.
- Credential inputs use password mode with autofill, copying, and reveal
  controls disabled. Their drafts are memory-only; a temporary background
  transition preserves them so the second key can be copied, while leaving the
  page, process destruction, or a successful save/reset clears them.
- Editing a single model invalidates only that model's test. Editing the shared
  Base URL invalidates both. Settings show configured/not-configured state only;
  an empty credential field preserves the existing credential and explicit
  removal requires confirmation.
- “Clear chats” removes conversation data only. “Reset all configuration”
  separately removes both fixed credential aliases, non-secret preferences,
  and chats after confirmation.

## Phase F1/F2 Responses streaming core

- The Responses request builder is the sole wire-format owner. It sends the
  selected Sol or Terra model, one supported reasoning effort, at most twelve
  complete text-only history turns, current-message images only, native
  `web_search` with automatic tool choice and source inclusion, `store: false`,
  and `stream: true`.
- NetworkKit streaming is framed as UTF-8 SSE (including CRLF/LF, comments,
  arbitrary byte splits, final unterminated events, and optional `[DONE]`).
  Normal completion uses `response.completed`. A validated
  `response.output_text.done` is accepted only as a compatibility terminal when
  a clean 2xx close omits the trailing completion frame; `[DONE]` and `dataEnd`
  alone never prove success. Pre-status delivery is bounded at 2,048 chunks / 8
  MiB so normal NetworkKit callback ordering is not mistaken for overflow.
  Late callbacks after `dataEnd`, cancellation, or completion are ignored, and
  the native request is destroyed at most once.
- The event decoder emits typed lifecycle/text/search/source/usage events only.
  It discards reasoning text, never duplicates `response.output_text.done`,
  validates and de-duplicates sources/citations, and retains no raw provider
  payload, request body, image Data URL, response body, or credential for
  logging or persistence.
- The shared local and on-device test manifests contain the same contract
  cases, including streaming, orchestration, and chat-UI contracts. Phase F3
  creates local turns, checkpoints assistant drafts, and exposes a safe typed
  chat projection without calling an external API in tests.

## Phase G chat UI and session management

- The chat header has one route-owned navigation surface: session drawer,
  model selector, and new-chat action. The composer supports keyboard-safe
  multi-line input, explicit send/stop, three approved efforts, and an xhigh
  latency/usage warning. Empty-state suggestions only fill the draft.
- `LazyForEach` uses stable message IDs with append/final-row notifications,
  preserves a reader's position when unpinned, and follows an explicitly sent
  or pinned conversation. The session drawer sorts most-recent-first and
  limits opening, renaming, and deletion to idle streams.
- `MarkdownMessage` uses the pinned Markdown Hybrid adapter in incremental
  mode while streaming and a final parse when complete. HTML and media plugins
  are disabled; links are revalidated in the platform adapter before opening.
  Answer details show the persisted model label, effort, and returned usage
  without exposing editable model IDs in the daily chat surface.
- Failure banners map the typed safe category to actionable Chinese copy, so
  authentication, rate limit, timeout, network, invalid-request, and interrupted
  responses are distinguishable without displaying provider text.

## Phase H media acquisition

- PhotoViewPicker staging first uses the documented asynchronous read-only URI
  opener with bounded grant-propagation retries. On nova 14, a descriptor-only
  `fileIo.openSync` compatibility fallback remains for the observed async-open
  failure, then bytes copy asynchronously into app-owned staging with
  bounded short-read/short-write loops until EOF. This avoids assuming a
  granted content URI supports `stat` or one-shot copying; partial files are
  deleted and system URIs never enter persistence.
- Camera output already targets an app-owned destination. Gallery and camera
  paths then share the same decode, orientation, 2048-pixel edge, 2 MiB output,
  thumbnail, preview, removal, and request-only Data URL lifecycle.
- Valid screenshots and PNGs without EXIF continue as unrotated images.
  Documented orientation strings and numeric `1..8` values are normalized, and
  request Base64 is produced only after every expected file byte is read.

## Phase A prerequisite

Install the following through the official Huawei developer download and SDK
Manager flow while signed in with the developer account that will own local
debug signing:

- DevEco Studio **6.1.1 Release**. Keep the existing DevEco Studio 3.1
  installation in place until a debug HAP has installed successfully.
- HarmonyOS SDK 6.1.1 / **API 24** for compile and target.
- HarmonyOS 6.1 / **API 23** compatibility support.
- The Node, OHPM, Hvigor, and HDC tools supplied or recommended by that
  DevEco installation.

Do not use the globally installed `ohpm 1.2.0` or DevEco Studio 3.1 to
generate or build this application. They predate the required API baseline.

The Huawei Download Center requires an authenticated developer session before
it exposes tool-version download URLs. Signing certificates, private keys,
profiles, and their passwords must stay local to the developer machine and
must not be committed.

## Phase A project contract

The checked-in shell was created as a minimal Stage-model phone application at
the repository root with these immutable values. If it must be recreated, use
DevEco Studio 6.1.1 and preserve every value below:

| Setting | Value |
| --- | --- |
| Project name | `Tangbao` |
| Application display name | `糖包` |
| Bundle name | `com.monas.tangbao` |
| Module | Single `entry` module |
| Device type | `phone` only |
| Compile SDK | HarmonyOS 6.1.1 / API 24 |
| Target SDK | API 24 |
| Compatible SDK | API 23 |
| Initial page | Generated empty Stage ability page |

The shell includes root `AppScope/`, `entry/`, `build-profile.json5`,
`hvigor/`, and OHPM wrapper files. Do not add chat, network, database,
key-storage, media, or third-party dependencies during this bootstrap phase.

Before generation, initialize Git if this checkout does not already have a
`.git` directory. The supplied `.gitignore` excludes build output, local SDK
state, device diagnostics, and signing material. Keep any signing passwords,
private keys, certificates, profiles, and machine-specific signing overlays
outside tracked `build-profile.json5` configuration.

## Required local checks

On Windows, use the build helper from a plain PowerShell session. It activates the
DevEco-supplied tools only in its own process, so it does not rely on the old
global OHPM installation or persist environment changes. Replace
`<DevEcoStudio>` with the IDE installation directory.

```powershell
.\scripts\build.ps1 -Task tasks -DevEcoStudioHome '<DevEcoStudio>'
.\scripts\build.ps1 -Task all -DevEcoStudioHome '<DevEcoStudio>'
```

## Temporary debug relay ingress

For an authorized, temporary end-to-end relay test only, inject the deployment
HTTPS ingress at build time. This is not a Settings value and does not start a
tunnel or relay service:

```powershell
.\scripts\build.ps1 -Task assembleApp -RelayIngress 'https://relay.example.test' -DevEcoStudioHome '<DevEcoStudio>'
```

`-RelayIngress` accepts only an HTTPS origin/path without credentials, query,
or fragment. The helper generates an ignored ArkTS file before the build and
always restores its unconfigured default in `finally`; the temporary ingress
is therefore present only in the resulting HAP, never in a tracked source
file or normal build. Do not pass a secret or commit the generated file.

For a local TLS debugging route whose private CA is not in the emulator system
store, add `-RelayCaPemPath '<temporary PEM path>'` with `-RelayIngress`. The
helper reads one local PEM certificate without printing it, rejects missing,
chained, malformed, or over-8,000-byte inputs, and clears the generated CA
value in the same `finally` cleanup. This is debug-only; normal and production
builds use the system trust store only.

## macOS build and own-phone install

On Apple Silicon macOS, use `scripts/build-macos.sh`. It accepts either the
installed `/Applications/DevEco-Studio.app` bundle or its `Contents` directory,
checks the bundled JBR,
Node, OHPM, Hvigor, HDC, and SDK layout, and exports `DEVECOSTUDIO_HOME`,
`DEVECO_SDK_HOME`, `NODE_HOME`, `JAVA_HOME`, and `PATH` only for the helper
process. It first uses
`DEVECOSTUDIO_HOME`, otherwise it discovers a single DevEco-named bundle in
`/Applications` or `~/Applications`; pass `--deveco-studio` whenever more than
one installation exists. It never edits shell profiles, signing configuration,
or persistent environment values.

```bash
./scripts/build-macos.sh --help
./scripts/build-macos.sh tasks
./scripts/build-macos.sh all
./scripts/build-macos.sh domainTests
```

If discovery reports multiple installations, add
`--deveco-studio '/Applications/<DevEco bundle>.app'` to select the intended
bundle explicitly.

Use DevEco Studio to create and verify local Huawei debug signing material; do
not add certificates, private keys, profiles, passwords, or local signing
overlays to the repository. A normal build may produce an unsigned HAP, which
is only suitable for simulator validation and must not be installed or
described as installable on a physical phone.

For a personally owned nova 14, enable USB debugging in Developer options,
connect a data cable, and approve the device prompt. After DevEco has produced
and locally verified one signed HAP, pass that exact file and HDC target
explicitly—this helper does not select, sign, or validate a HAP for you:

```bash
./scripts/build-macos.sh device-status
./scripts/build-macos.sh --target '<HDC target>' --hap '<locally signed HAP>' install
./scripts/build-macos.sh --target '<HDC target>' start
```

Keep target IDs, HDC output, local paths, signing material, credentials, and
device logs out of Git. Use the
[nova 14 acceptance checklist](docs/release/NOVA14_ACCEPTANCE_CHECKLIST.md)
for the signed-device session and record only its sanitized result fields.

## Phase C domain tests

The pure domain test vectors run from the shared ArkTS test-case file through
both a reproducible local runner and the official HarmonyOS `ohosTest` target:

```powershell
.\scripts\build.ps1 -Task domainTests -DevEcoStudioHome '<DevEcoStudio>'
```

The command first executes `scripts/run-domain-contract-tests.mjs` with the
DevEco-bundled TypeScript compiler, then compiles the API 24-compatible
`entry@ohosTest` HAP. On-device Hypium execution still requires a locally
signed test HAP and an attached API 23-compatible device; no signing material
is stored in this repository.

Record the resulting IDE, SDK, OHPM, Hvigor, Node, and HDC versions in the
task log. Run `hdc version` and `hdc list targets` from the same DevEco tool
environment before device validation. The build is ready for later phases only
when the unsigned HAP builds and a locally signed debug HAP installs on a
phone running the API 23-compatible HarmonyOS 6.1 baseline.

## Verified DevEco command-line build

The Phase A toolchain was verified with DevEco Studio 6.1.1.290, bundled
HarmonyOS SDK 6.1.1.125 (API 24 Release), Node 18.20.1, OHPM 6.1.2.285,
Hvigor 6.24.3, and JBR 21.0.8. API 23 is expressed as
`compatibleSdkVersion: "6.1.0(23)"`; it is not a separate SDK installation.

In a plain PowerShell session, use the tools supplied by DevEco Studio and set
the following values for that process only. Replace `<DevEcoStudio>` with the
IDE installation directory.

```powershell
.\scripts\build.ps1 -Task all -DevEcoStudioHome '<DevEcoStudio>'
```

The wrapper sets `DEVECO_SDK_HOME`, `NODE_HOME`, `JAVA_HOME`, and the needed
tool directories on `PATH` only for its process and child commands. It does
not persist any environment values. If `DEVECOSTUDIO_HOME` is already set,
the `-DevEcoStudioHome` argument may be omitted.

`DEVECO_SDK_HOME` must be the `sdk` directory itself, not its `default` or
`openharmony` child. The command produces an unsigned HAP until a local debug
signing configuration is created through DevEco Studio; do not commit that
configuration or its signing material.

## Local-only material

Never commit signing material, device logs, build output, local SDK paths,
connection profiles, API keys, or generated runtime authentication settings.
The Desktop Codex and VS Code Codex connection profiles are unrelated to this
application setup and must remain unchanged.

## v1.0.0 release packaging

Release assets are generated locally and uploaded to GitHub Releases only. The
repository ignores both `*.hap` and `release-artifacts/`; neither an HAP nor
its checksum belongs in ordinary Git history.

Build with the approved DevEco toolchain first. The release packager accepts
only a HAP below `entry/build/`, writes exactly these two files to the ignored
`release-artifacts/` directory, and never creates or changes a signing
configuration:

```text
Tangbao-v1.0.0-release.hap
Tangbao-v1.0.0-release.hap.sha256
```

Use an explicit source path after the final build. This is the preferred route
because DevEco output directories do not always encode the build mode:

```powershell
.\scripts\package-release.ps1 `
  -SourceHap '.\entry\build\default\outputs\default\app\entry-default.hap' `
  -BuildMode Release `
  -DistributionTarget SimulatorOnly
```

The automatic source selector is deliberately opt-in and succeeds only when
one HAP path unambiguously contains the selected `Debug` or `Release` mode.
It never chooses a newest/nearest HAP silently:

```powershell
.\scripts\package-release.ps1 -SelectFinalBuild Release -DistributionTarget SimulatorOnly
```

### Simulator package versus Huawei device package

An unsigned HAP is an emulator/simulator validation artifact only. It must not
be described as installable on a physical phone. The checked-in project has no
signing configuration or signing material, so the normal build evidence in
this repository is unsigned emulator evidence.

A physical-device release package must be signed with the publisher's Huawei
official certificate, private key, provisioning profile, and password in the
local DevEco environment. Those files and values must remain outside the
repository. After Huawei tooling has verified the resulting signature, package
that exact HAP using the explicit acknowledgement below. The script rejects a
source whose name says `unsigned`; it does not create or cryptographically
validate a signature itself.

```powershell
.\scripts\package-release.ps1 `
  -SourceHap '<locally verified Huawei-signed HAP under entry\build>' `
  -BuildMode Release `
  -DistributionTarget HuaweiDevice `
  -HuaweiSignatureVerified
```

Before upload, compare the local SHA-256 result with the companion file. Upload
both generated files as GitHub Release assets, then use
[`docs/release/GITHUB_RELEASE_NOTES_v1.0.0.md`](docs/release/GITHUB_RELEASE_NOTES_v1.0.0.md)
as the release body. Do not publish a device-installation claim until the
Huawei-signed-device checklist in that template is complete.

### Privacy and release safety

- API keys remain in HarmonyOS Asset Store on the user's device. They do not
  belong in RDB, Preferences, logs, error reports, HAP assets, release notes,
  screenshots, or this repository.
- The configured API base URL, current prompt, current attached images, and
  limited conversation context are sent directly from the device to the
  user's configured AI service to answer a request. Conversation data and
  attachment caches remain local unless the user clears them; no Tangbao
  server relays or synchronizes them.
- Run the sanitized security scan before every upload. It never emits matching
  secret content and intentionally excludes build output, logs, local
  configuration, and Codex connection profiles:

  ```powershell
  .\scripts\Invoke-ReleaseSecurityScan.ps1
  ```

  Its current baseline record is
  [`docs/release/SECURITY_SCAN_RECORD.md`](docs/release/SECURITY_SCAN_RECORD.md).
  Resolve every failure before upload.

- GitHub access currently requires a proxy-capable network session. Configure
  that session outside this repository; never place proxy credentials, GitHub
  tokens, or release assets in source control. This repository contains no
  release-publishing command.

See [`docs/release/BUILD_WARNING_DISPOSITION.md`](docs/release/BUILD_WARNING_DISPOSITION.md)
for the warnings that need confirmation during the final signed build.
