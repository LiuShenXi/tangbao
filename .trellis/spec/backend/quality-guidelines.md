# Backend Quality, Builds, and Release Security

> Required verification for Tangbao backend/infrastructure changes.

## 1. Scope / Trigger

- **Trigger:** any change under `entry/src/main/ets/domain/` or `infrastructure/`, a test, a build script, dependency/build profile, or release/security workflow.
- **Scope:** `scripts/build.ps1`, `scripts/run-domain-contract-tests.mjs`, `scripts/Invoke-ReleaseSecurityScan.ps1`, and `entry/src/ohosTest/ets/test/`.
- There is no separate lint command currently configured. Passing a compile/build is not enough: use contract tests, device smoke for Kit boundaries, clean build, and the sanitized security scan appropriate to the change.

## 2. Signatures

```powershell
# Current supported orchestrated build/test tasks
.\scripts\build.ps1 -Task tasks
.\scripts\build.ps1 -Task clean
.\scripts\build.ps1 -Task assembleApp
.\scripts\build.ps1 -Task domainTests
.\scripts\build.ps1 -Task all

# Sanitized release scan (writes category/count report only)
.\scripts\Invoke-ReleaseSecurityScan.ps1
```

`build.ps1 -Task domainTests` runs `scripts/run-domain-contract-tests.mjs` and compiles `entry@ohosTest` with Hvigor. `entry_test` is a `feature` test module, matching DevEco 6.1's template; a second `entry` module compiles but cannot install beside the app. `-Task all` installs dependencies, cleans, and assembles the app.

## 3. Contracts

- Use strict ArkTS types and existing narrow ports; do not route pages through `relationalStore`, Asset Store, NetworkKit, picker APIs, or untyped provider JSON.
- Preserve the one-owner boundaries: request wire fields in `ResponsesRequestBuilder`, provider parsing in `ResponsesEventDecoder`, RDB in `TangbaoDatabase`/repository, and non-secret settings in `AppSettingsRepository`.
- Every changed cross-layer contract needs a focused test with explicit assertion points. Update the test file named by the relevant backend spec rather than relying on a broad UI test.
- Clean build verification uses the project script, not an assumed global toolchain. Do not commit HAPs, private signing material, local connection/auth profiles, generated logs, or build folders.
- `Invoke-ReleaseSecurityScan.ps1` scans tracked/untracked source, working-tree diff, and git history for private-key blocks, OpenAI-style tokens, bearer authorization values, credential-like assignments, and HAP artifacts. It excludes build/log/local-config/connection-profile paths deliberately and emits only categories/counts.
- A scanner finding or scanner execution failure blocks release. Never “fix” it by adding an ignore, logging the matched secret, or committing generated scan/build output.

## 4. Validation & Error Matrix

| Change/risk | Required evidence | Failure disposition |
| --- | --- | --- |
| Domain policy, mapper, request builder, SSE decoder, error mapping | targeted contract test + `-Task domainTests` | Do not merge on assertion or ohosTest compilation failure. |
| RDB/schema/checkpoint/cleanup | `PersistenceContractCases.ets` plus platform persistence smoke where Kit behavior changes | Failed migration/rollback/cleanup assertion blocks release. |
| Asset Store/Preferences | `InfrastructureContractCases.ets` plus platform security smoke where native adapter changes | Any secret-boundary or sanitization failure blocks release. |
| Image/media adapter | `MediaContractCases.ets`; clean app build for Image/File/Picker Kit integration | Do not accept a local-only mock pass as device evidence. |
| Network transport/orchestration | `StreamingContractCases.ets` and `ChatOrchestratorContractCases.ets` | Tool fallback, framing, terminal ordering, or redaction regression blocks release. |
| Build profile/dependency/scripts | `-Task all` clean output | Resolve toolchain/dependency errors; do not claim a stale package passed. |
| Release candidate | `Invoke-ReleaseSecurityScan.ps1` exits 0 | Any finding/failure blocks release; report no secret content. |

## 5. Good / Base / Bad Cases

- **Good:** modify `ResponsesEventDecoder`, extend its malformed/tool-incompatibility tests, run `.\scripts\build.ps1 -Task domainTests`, then run a clean `-Task all` before packaging.
- **Good:** before a release, run `.\scripts\Invoke-ReleaseSecurityScan.ps1`; keep only its sanitized category/count report inside the repository artifact location.
- **Base:** a comment-only backend spec update needs link/whitespace validation but does not require a HAP build.
- **Bad:** run only `hvigorw assembleHap` after changing an SSE parser or schema migration, then assume behavior is verified.
- **Bad:** commit a `.hap`, signing key, `connection.json`, `auth.json`, local build log, or an actual scanner match to explain the failed scan.

## 6. Tests Required

Use this mapping when adding/changing a contract:

| Area | Required suite/assertions |
| --- | --- |
| Responses/SSE/search | `StreamingContractCases.ets`: exact DTO, arbitrary chunk boundaries, terminal event, error sanitization; `ChatOrchestratorContractCases.ets`: once-only fallback/checkpoint ordering. |
| RDB | `PersistenceContractCases.ets`: v0–v3 migration, rollback, rows/paths, transaction ordering, cleanup retry, stale checkpoint prevention; `PlatformPersistenceSmoke.test.ets` for native path. |
| Secrets/settings | `InfrastructureContractCases.ets`: aliases/race/sanitization/allowlist/flush; `PlatformSecuritySmoke.test.ets` for native path. |
| Media | `MediaContractCases.ets`: EXIF/bounds/cap/cleanup/draft ownership/Data URL preconditions; `PlatformMediaSmoke.test.ets`: native no-EXIF ImageKit decode. |
| Error/log/security | nearest fixture suite must assert raw text is absent; release scan must exit successfully and print no matches. |

Run the smallest relevant suite during development, then `.\scripts\build.ps1 -Task domainTests`. Run `.\scripts\build.ps1 -Task all` for changed production ArkTS, Kit integration, dependencies, or build scripts. Run the release scan for every release candidate.

## 7. Wrong vs Correct

### Wrong

```powershell
# The app happened to compile; no contract or secret-boundary verification occurred.
.\hvigorw.bat assembleHap
git add .\entry\build\outputs\default\entry-default-signed.hap
```

### Correct

```powershell
.\scripts\build.ps1 -Task domainTests
.\scripts\build.ps1 -Task all
.\scripts\Invoke-ReleaseSecurityScan.ps1
# Commit source/tests/specs only; do not commit generated HAPs or secret material.
```
