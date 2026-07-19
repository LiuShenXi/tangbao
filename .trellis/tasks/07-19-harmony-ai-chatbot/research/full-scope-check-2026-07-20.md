# Phase 2.2 full-scope check

Date: 2026-07-20

## Scope and method

This is a full working-tree review. The repository has no `HEAD` commit, so
the review used `git status`, a complete tracked-source inventory, direct code
path inspection, contract tests, clean builds, and an emulator smoke instead
of a `git diff HEAD` comparison. No credential, connection profile, signing
material, request body, Data URL, or provider response was read or recorded.

The reviewed flow is: ArkUI onboarding/chat/settings -> application
configuration/orchestration -> domain policies/ports -> Asset Store,
Preferences, RDB, media files, Responses SSE, and the native URL launcher.

## Findings fixed

1. **The application container accepted an overly broad context type.**
   `ApplicationContainer` now requires `common.UIAbilityContext`, matching its
   system media-picker dependency. This removes the container's structural
   context assertion and makes the system-picker contract explicit.

2. **The Image Kit adapter widened a domain image with a structural cast.**
   `HarmonyImageCodec` now keeps `PixelMap` handles in a private map keyed by
   the typed `DecodedImage`. The domain contract remains media-neutral and no
   native handle can cross it or be retained by callers.

3. **Preferences Kit calls could surface raw platform failures.**
   `HarmonyPreferenceStore` now converts every read/write/load failure into
   `PreferencesFailure`, including a failed lazy instance load. The latest
   clean app build no longer emits the earlier Preferences may-throw warnings.

## Full-scope acceptance evidence

- Sol and Terra use one validated HTTPS base URL with independent fixed Asset
  Store aliases; default selection is Terra with `medium`, while effort is
  persisted per model. Key values remain request-bound and never enter RDB,
  Preferences, AppStorage, view state, or diagnostics.
- The typed Responses path uses `/responses`, SSE, `store: false`, normal
  streams for all efforts, up to 12 completed text turns, stop/retry/regenerate
  state ownership, and a single tool-free retry only for typed search
  incompatibility.
- Media flow limits a draft to four images, uses system gallery/camera
  adapters, normalizes to the documented dimensions/size cap, keeps Data URLs
  request-local, excludes historic images from future requests, and queues
  attachment cleanup with session deletion.
- Native web search is declared automatically with `tool_choice: auto` and
  source inclusion. Decoder, persistence, and presentation share typed,
  HTTP(S)-only source normalization; reopened sessions recover sources.
- Local RDB sessions/usage, settings, theme/font/reduced-motion handling,
  launcher resources, and accessible labels are connected through typed
  application projections rather than UI access to platform stores.

## Verification

| Check | Result |
| --- | --- |
| Node domain/infrastructure contracts | 72/72 passed |
| `scripts/build.ps1 -Task domainTests` | passed; `entry@ohosTest` HAP compiled |
| `scripts/build.ps1 -Task all` | passed; clean unsigned app package produced |
| Release security scan | passed; no HAP, private key, token, bearer value, or credential assignment found |
| API-24 emulator `127.0.0.1:5555` | latest unsigned HAP installed; `EntryAbility` started; unauthenticated `uitest dumpLayout` succeeded |

## Remaining limitations / warning disposition

- A nova 14 physical-device pass is still required for real credentials,
  camera/gallery behavior, dark mode, largest font scale, reduced motion, and
  screen-reader order. No live provider request was performed in this check.
- This workspace deliberately has no signing profile or material. Hvigor's
  unsigned-HAP/app warning is expected and cannot be resolved without local
  signing authority.
- `@cangjie-tpc/markdown_hybrid` 1.3.6 emits its own `page_show` resource
  collision/source-map/bytecode-HAR-obfuscation warnings. The dependency is
  documented and its colliding resource is not used by the app.
- Remaining ArkTS may-throw and deprecation diagnostics are SDK declarations
  at guarded FileIO/Image/RDB/Asset/Network/UI boundaries. They do not expose
  error bodies or secrets; replacing deprecated `packing`, `decode`, and
  `onScroll` needs a separately validated API-23-compatible SDK migration.
- Three narrow assertions remain solely for HarmonyOS Kit interop: a host
  context must be narrowed to `UIAbilityContext` for `startAbility` and file
  URI access, and platform `BusinessError.code` must be read for safe error
  categorisation. Attempts to replace the latter with structural interfaces
  are rejected by ArkTS `arkts-no-structural-typing`; no app payload is cast.
