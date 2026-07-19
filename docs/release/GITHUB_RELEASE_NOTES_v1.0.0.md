# Tangbao v1.0.0

## Release assets

Attach exactly these locally generated files to the GitHub Release. Do not add
them to a Git commit:

- `Tangbao-v1.0.0-release.hap`
- `Tangbao-v1.0.0-release.hap.sha256`

## Installation status — select exactly one before publishing

- [ ] **Simulator-only package.** This asset is an unsigned emulator validation
  package. It is not represented as installable on a physical Huawei phone.
- [ ] **Huawei physical-device package.** This asset was signed locally with
  Huawei official signing material and its signature was verified using the
  relevant Huawei tooling before upload. Signing material is not in this
  repository or release.

Do not publish the release until exactly one statement is true. If signature
verification has not been completed, select the simulator-only statement or
stop the release; do not imply that an unsigned HAP is a physical-device
installer.

## What is included

- Native HarmonyOS phone chat application for Sol and Terra Responses API
  services configured by the user.
- Local conversation management, attachment handling, automatic web search
  citations, usage summaries, and accessibility/theme support.

## Privacy

- API keys are stored on-device in HarmonyOS Asset Store, not in this release
  asset, the repository, logs, or normal application storage.
- Prompts, current attached images, and limited conversation context are sent
  directly to the AI service configured by the user when a request is made.
- Tangbao has no relay server, account system, or cloud conversation sync in
  this release. Local conversations can be cleared in the app.

## Integrity check

Compare the HAP SHA-256 result with the companion checksum file before
installation. The checksum is an integrity check; it is not a substitute for
Huawei signature verification for a physical-device package.

## Publisher checklist (do not include this checklist in an end-user claim)

- [ ] Clean debug and release builds completed with the approved DevEco Studio
  6.1.1 / API 24 toolchain.
- [ ] `docs/release/BUILD_WARNING_DISPOSITION.md` was reviewed and all blockers
  were resolved or explicitly accepted.
- [ ] `scripts/Invoke-ReleaseSecurityScan.ps1` passed with no findings.
- [ ] Nova 14 physical-device acceptance was completed when publishing a
  Huawei physical-device package.
- [ ] Only the HAP and its `.sha256` file are being uploaded as release assets.
- [ ] GitHub release upload is being performed through the currently required
  proxy-capable network session. Proxy credentials and GitHub tokens remain
  outside this repository and release body.
