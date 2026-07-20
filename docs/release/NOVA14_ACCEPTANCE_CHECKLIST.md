# Nova 14 physical-device acceptance checklist

Use this checklist only with a locally Huawei-signed HAP. It records a test
result, not credentials, prompts, HDC logs, raw responses, device serials, or
local file paths. Do not attach device diagnostics to this document.

## Sanitized test record

| Field | Value |
| --- | --- |
| Date | |
| Tester | |
| App version/build label (non-secret) | |
| Device | Huawei nova 14 (TLR-AL00) |
| HarmonyOS version | |
| Build type | Locally Huawei-signed debug / release |
| Overall result | Pass / blocked / fail |
| Follow-up issue IDs or sanitized evidence references | |

## Preflight and signed install

- [ ] DevEco Studio 6.1.1 Release and the API 24 SDK are selected; the project
  still declares API 23 compatibility.
- [ ] `scripts/build-macos.sh all` (or the equivalent Windows command) completes
  cleanly with the selected DevEco toolchain.
- [ ] DevEco Studio creates and verifies the local Huawei signing result. No
  certificate, private key, profile, password, or local signing file is copied
  into this repository.
- [ ] The phone has USB debugging enabled and the user approves the connection.
- [ ] `scripts/build-macos.sh device-status` lists a connected target. Record
  connected/disconnected status only; do not record a target ID or HDC output.
- [ ] The exact signed HAP is installed only with an explicit target and HAP:
  `scripts/build-macos.sh --target '<HDC target>' --hap '<locally signed HAP>' install`.
  No unsigned HAP is represented as phone-installable.
- [ ] `scripts/build-macos.sh --target '<HDC target>' start` opens Tangbao
  without a startup crash.

## Onboarding and privacy

- [ ] First run shows the configuration/onboarding flow and the service-root
  default.
- [ ] Sol and Terra connection tests each report only success or a sanitized
  failure category. Do not record Base URLs, API keys, request text, headers,
  or response content.
- [ ] After both tests succeed, restarting the app enters chat without asking
  for credentials again.
- [ ] Force-stop Tangbao and relaunch it; the app still enters chat. Then perform
  one local overwrite install and confirm the two configured aliases remain
  available. “Reset all configuration” is the only tested action that removes them.
- [ ] Settings shows credential configured/not-configured state without
  displaying stored values.
- [ ] A visual inspection confirms credentials, prompts, image data, and raw
  responses are absent from ordinary in-app diagnostic surfaces.

## Core chat, media, search, and sessions

- [ ] Terra with standard (`medium`) streams a text response, can stop, copy,
  and regenerate the latest assistant answer.
- [ ] For each text test, confirm the text appears in an assistant bubble and the
  assistant turn reaches a completed state; never count the matching user prompt
  itself as a successful response.
- [ ] Sol and all offered reasoning strengths (`medium`, `high`, `xhigh`) work
  for a normal text request; the highest option shows its slower/usage warning.
- [ ] A request that uses automatic web search displays a compact activity
  state and opens only an `http` or `https` source when tapped.
- [ ] Album selection and camera capture are tested separately. Each allows one
  to four images, shows preview and removal, and rejects a fifth image with a
  clear message; a valid gallery photo must not report “图片无法使用”.
- [ ] Gallery URI staging opens the granted read-only descriptor on nova 14,
  then completes bounded asynchronous short-read/short-write copying before
  normalization; do not accept a mock-only pass for this boundary.
- [ ] A valid normalized image request completes; cancelling a picker creates
  no error message.
- [ ] New, rename, reopen, and delete session actions work; deletion removes
  the session from the list and does not affect another session.

## Lifecycle, network, and accessibility

- [ ] Sending while offline, receiving an authentication failure, and a timeout
  each present a comprehensible category and recovery path without raw details.
- [ ] Authentication, rate limit, timeout/network, invalid request, and interrupted
  responses do not all show the same generic banner; each uses safe category copy.
- [ ] Backgrounding/foregrounding during a stream does not expose reasoning;
  an interrupted response is clearly retryable.
- [ ] The fixed light theme, enlarged system text, and portrait one-hand controls
  remain readable and usable even when the phone itself uses dark mode.
- [ ] The loading ribbon respects the available reduced-motion/static setting.
- [ ] Screen-reader focus and Chinese labels reach navigation, composer,
  attachment actions, model/effort selectors, and session controls.

## Result summary

| Area | Pass / fail / blocked | Sanitized observation or evidence reference |
| --- | --- | --- |
| Preflight and signed install | | |
| Onboarding and privacy | | |
| Text and model switching | | |
| Media | | |
| Search and citations | | |
| Sessions | | |
| Lifecycle and network | | |
| Accessibility | | |

If any item is blocked, record the category and a sanitized reproduction
summary in an issue. Keep device logs, screenshots containing user content,
credentials, and raw network data out of this repository.
