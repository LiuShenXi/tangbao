# Phase J Usage and Visual Polish Verification

Date: 2026-07-20

## Scope verified

- Settings reads a local, typed usage summary through `UsageStatisticsPort`.
  The page never reads RDB rows directly.
- The summary scans persisted sessions/messages and uses the existing
  `aggregateTokenUsage` policy as the only aggregation owner. It reports
  Terra and Sol separately with successful request count plus input, output,
  and total tokens.
- Only completed assistant messages count. Failed/incomplete responses are
  excluded. A completed response without provider final usage still counts as
  a successful request and contributes zero tokens; this is displayed without
  inventing a value or a price estimate.
- Per-answer usage details remain the existing persisted model/effort/token
  view; no raw model ID is exposed on the ordinary conversation surface.
- Settings now uses contrast-reviewed sugar-plum light/dark semantic palette
  values, honours 0.85x–2x system font scaling, uses 48vp interactive targets
  for text inputs and actions, and supplies labels for every Settings control
  including reasoning buttons and the reduced-motion toggle.
- Launcher resources now contain an original sugar-wrapper knot mark. The
  shared adaptive launcher icon is only in `AppScope`; entry owns only its
  independent vector start-window icon. Old duplicate layered image PNGs and
  the undersized 144px startup icon were removed.

## Automated validation

| Check | Result |
| --- | --- |
| `scripts/run-domain-contract-tests.mjs` with DevEco Node | 69/69 passed |
| `scripts/build.ps1 -Task domainTests` | passed; contracts plus `entry@ohosTest` HAP compile |
| `scripts/build.ps1 -Task all` | clean, unsigned app package passed |

Build logs contained no icon-resource or SVG-dimension warning. Existing
non-blocking warnings remain: the third-party Markdown dependency declares an
already-used `page_show` resource string, ArkTS reports pre-existing
may-throw/deprecation diagnostics, and signing is intentionally absent from
the repository.

## Sanitization and remaining device checks

No credentials, request headers, provider payloads, response identifiers, or
device logs are recorded in this report. No network/service probe was run.

The real-device acceptance still needs a nova 14 pass for dark mode, largest
font scale, local reduced-motion setting, screen-reader order, and final
launcher/start-window rendering. The build validates the resource format and
references, but it is not a substitute for that visual/device review.
