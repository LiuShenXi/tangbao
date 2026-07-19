# Phase H3 / Phase I UI Integration Verification

## Delivered UI wiring

- `ChatPage` exposes separate gallery and camera controls. Both flow through
  the injected composer service, which delegates to the existing
  PhotoViewPicker / CameraPicker media core.
- The composer renders normalized-image thumbnails with an explicit remove
  action. Cancellation produces no user-visible error; a fifth attachment and
  a failed normalization use fixed local feedback text.
- A send accepts text, images, or both. Draft ownership moves to the current
  user message only after the streaming-turn transaction succeeds. A rejected
  transaction restores the draft without duplicating the local normalized
  file.
- The request encoder reads only normalized sandbox files immediately before
  request construction and produces ephemeral `data:image/...;base64,...`
  values. Data URLs are not added to entities, view state, repository rows, or
  diagnostics. Retries re-encode the one persisted attachment for the target
  user turn; historic turn images remain absent from request history.
- `SearchSources` is rendered for each assistant message through a typed
  message-id projection. This restores clickable citations after reopening a
  session. The existing platform `openLink` adapter remains the final
  HTTP/HTTPS enforcement point. The typed search-fallback notice is visible
  beside the affected assistant response.

## Automated verification

- `node .\\scripts\\run-domain-contract-tests.mjs`: **72 passing**.
- `scripts/build.ps1 -Task domainTests`: **72 passing**, `entry@ohosTest`
  ArkTS compilation and HAP packaging successful.
- `scripts/build.ps1 -Task all`: clean and production app build successful.

The build reports existing non-fatal ArkTS exception/deprecation warnings,
the markdown package source-map warning, and unsigned local build warnings.
No provider credential, configured endpoint, request body, base64 image value,
or response identifier was read or recorded in this note.

## Simulator smoke check

- Online target: `127.0.0.1:5555`.
- Installed the generated unsigned debug HAP and started
  `com.monas.tangbao` / `EntryAbility` successfully.

## Manual device checks still required

1. Pick 1--4 gallery images, remove a thumbnail, cancel a picker, and verify
   that selecting a fifth image shows local feedback without opening a picker.
2. Capture a photo, cancel one camera attempt, then add another image.
3. Send text-plus-image and image-only turns on both models; retry once and
   confirm the image is not duplicated locally or resent as history.
4. Trigger a web-search response, expand its sources, open a safe citation,
   and reopen the session to confirm the same sources remain clickable.
