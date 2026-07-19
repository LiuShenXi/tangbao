# Build warning disposition — v1.0.0 release candidate

Date: 2026-07-20

This record turns previously observed build diagnostics into explicit release
decisions. It is not evidence that a signed release HAP or nova 14 acceptance
has been completed.

| Item | Evidence | Disposition for v1.0.0 | Release condition |
| --- | --- | --- | --- |
| Markdown Hybrid `page_show` resource collision | Phase B verification: the third-party package declaration wins and the app does not use the colliding resource. | Accepted only if the final clean build reports the same dependency-only collision and the app's required resources resolve normally. | Block if the collision changes owner, affects an app resource, or creates a new resource error. |
| Markdown Hybrid bytecode HAR not obfuscated | Phase B verification reported the dependency as not obfuscated by current Hvigor. | Accepted as a third-party packaging property, not as a security-control substitute. Review dependency licensing/version before publishing. | Block if the final toolchain turns this into a build error or the dependency changes unexpectedly. |
| ArkTS may-throw/deprecation diagnostics | Phase J verification records pre-existing diagnostics without an icon-resource or SVG-dimension warning. | Do not suppress or blanket-ignore them. Re-run the final clean debug and release builds and record only unchanged, understood diagnostics. | Block on new diagnostics, warnings promoted to errors, or a diagnostic in changed release/signing flow. |
| Signing absent from repository | Deliberate project design; no certificate, private key, profile, or password is tracked. | This is correct for source control. An unsigned HAP is restricted to simulator validation. | Block physical-device release until a locally Huawei-signed HAP has been verified and the release-note device statement is selected. |
| Earlier Hvigor global-cache failure | Phase I recorded a local tool-cache failure; Phase J subsequently recorded successful `scripts/build.ps1 -Task all` and domain tests. | Treat the earlier cache failure as superseded for the recorded environment, not as a product-code fix. | Block if the final release environment cannot complete the clean build without cache repair outside the repository. |

## Final build record to complete before publishing

- [ ] `scripts/build.ps1 -Task domainTests` completed with the approved DevEco
  toolchain.
- [ ] A clean debug build completed; command, tool versions, and warning
  counts were recorded without credentials or local paths.
- [ ] A clean release build completed; command, tool versions, and warning
  counts were recorded without credentials or local paths.
- [ ] Any physical-device asset was created only after local Huawei signature
  verification. No signing material was copied into this repository.
- [ ] The sanitized security scan passed and the selected GitHub Release note
  installation statement is true.

## Release packager regression verification

Date: 2026-07-20

- Corrected both boolean `Test-Path` expressions in
  `scripts/package-release.ps1` so each invocation is parenthesized before
  applying `-or`. This prevents PowerShell 5.1 from binding the second
  `-LiteralPath` to the first invocation.
- Ran a non-DryRun regression with a unique repository-local source and output
  below `entry/build/phase-k-package-regression/`.
- The run produced `Tangbao-v1.0.0-release.hap` and
  `Tangbao-v1.0.0-release.hap.sha256`; the packaged HAP digest matched the
  source and the companion checksum line matched the generated asset.
- A second invocation against the same output was rejected as an existing
  release candidate, and the packaged HAP digest remained unchanged.
- Cleanup deleted only the pre-enumerated regression files and empty test
  directories after absolute-path containment checks. The formal
  `release-artifacts/` directory was not modified.
