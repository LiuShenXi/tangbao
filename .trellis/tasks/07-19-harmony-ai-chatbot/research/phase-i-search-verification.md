# Phase I Search and Citation Verification

## Delivered core

- The Responses request builder declares native `web_search`, `tool_choice:
  auto`, and `web_search_call.action.sources` for every normal request. A
  tool-free shape is available only to the orchestrator's one compatibility
  retry after a typed `searchUnsupported` failure.
- `ResponsesEventDecoder` remains the sole raw payload boundary. It turns
  search/query/open-page/find-page signals into typed activity events, reads
  web-search source lists and URL citations, ignores reasoning text, and
  discards raw provider error text after deriving a fixed error category.
- Search-source normalisation is shared by decoding and presentation. It
  accepts only http/https, canonicalises URL identity, removes duplicates,
  bounds titles, derives a displayed domain, and preserves a valid citation
  range without storing unsafe URLs.
- `ChatOrchestrator` persists the existing typed source and tool-activity
  records on finalisation. It retries only once when the error category is
  `searchUnsupported`, marks that model unavailable only in the current
  process, retries without search, and exposes a typed no-network notice.
  Authentication, rate limiting, timeout, and generic invalid-request errors
  remain ordinary terminal failures.
- `SearchSources` is a standalone expandable ArkUI component. Its input is
  `SearchSource[]`; its opening callback receives a presentation-normalised
  URL, leaving the existing platform link adapter as the final http/https
  enforcement point.

## Contract evidence

- `node .\\scripts\\run-domain-contract-tests.mjs`: **69 passing** shared
  domain/infrastructure cases.
- Added Phase-I coverage exercises a normal response where the model does not
  search, a typed real search activity/source finalisation, search action
  event decoding, duplicate and unsafe citations, a compatibility retry that
  omits all three search fields, one-retry-only behaviour, and the prohibition
  on classifying authentication, rate-limit, or ordinary invalid requests as
  search incompatibility.
- No live provider request, configured URL, credential, request body, image
  data, raw response body, or provider response identifier was read or used.

## Build limitation

- `ohpm install` completed successfully. `hvigorw.bat test` did not start
  compilation because its global temporary project cache was already missing
  Hvigor's own `bin/hvigor.js`. The tool recommends deleting that cache, but
  the execution environment rejected the cache deletion; no project source or
  user data was modified. Re-run `scripts/build.ps1 -Task domainTests` and a
  clean production build with the approved DevEco Studio 6.1.1 toolchain once
  the local Hvigor cache is repaired.

## ChatPage integration boundary

- Import `SearchSources` and pass the typed sources belonging to each
  assistant message, with `ChatPlatformAdapter.openLink` as `onOpenSource`.
- Render `searchFallbackNotice(viewState.request.searchUnavailable)` beside
  the active/final assistant response so the tool-free fallback is visible.
- The current ChatPage was intentionally not edited in this phase; it needs a
  message-to-source projection when reopening persisted sessions before it can
  render historical citations.
