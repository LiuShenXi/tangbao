# Responses Streaming and Search Compatibility

> Executable network contract for Tangbao's only provider protocol: OpenAI Responses-compatible SSE.

## 1. Scope / Trigger

- **Trigger:** a change to request construction, SSE framing/decoding, model credentials on a request, or web-search behavior crosses the domain, infrastructure, and chat-orchestration layers.
- **Scope:** `entry/src/main/ets/infrastructure/network/ResponsesRequestBuilder.ets`, `ResponsesStreamTransport.ets`, `Utf8SseDecoder.ets`, `ResponsesEventDecoder.ets`, `NetworkKitStreamingAdapter.ets`, and the caller path in `application/chat/ChatOrchestrator.ets`.
- Tangbao supports the Responses endpoint only. Do not add a Chat Completions branch, provider registry, background-response retrieval, or a raw-JSON escape hatch.
- The authoritative completion signal is a decoded `response.completed`. A `[DONE]` frame is optional and cannot turn an incomplete stream into a successful result.

## 2. Signatures

```ts
// domain/ports/ChatPorts.ets
interface ResponsesNetworkPort {
  stream(request: ChatRequestContract, observer: ResponseStreamObserver): Promise<RequestCancellation>;
}

interface ChatRequestContract {
  baseUrl: string;
  selection: ModelSelection;
  history: Array<ChatMessage>;
  currentMessage: ChatMessage;
  currentImages: Array<RequestImageData>;
  assistantMessageId: string;
  webSearchEnabled?: boolean;
}

// infrastructure/network/ResponsesRequestBuilder.ets
class ResponsesRequestBuilder {
  build(input: ResponsesRequestBuildInput): ResponsesRequestBuildResult;
}
```

The built `ResponsesRequestDto` has `model`, `instructions`, `input`, `reasoning`, `store: false`, and `stream: true`. Normal calls additionally carry exactly:

```ts
tools: [{ type: 'web_search' }]
tool_choice: 'auto'
include: ['web_search_call.action.sources']
```

Only `ResponsesRequestBuilder` owns these wire names. `ResponsesEventDecoder` is the only consumer of unknown provider JSON and emits `ResponseStreamEvent`; pages, stores, and repositories must never parse or cast raw Responses payloads.

## 3. Contracts

### Request and credential boundary

- `baseUrl` is normalized before `'/responses'` is appended. `modelId` must be non-empty, at most 128 characters, and contain no whitespace or control characters.
- History is selected through `selectLatestTwelveTurns()` and is serialized as text-only `input_text` parts. At most four current images may be sent as `input_image` parts with `detail: 'auto'`; historical images never re-enter a request.
- The request only accepts `data:image/png`, `data:image/jpeg`, or `data:image/webp` Base64 URLs that pass `isSafeImageDataUrl()` (32 bytes through 12 MiB of text). Data URLs are request-ephemeral; they are not part of `ChatMessage`, `Attachment`, Preferences, RDB, UI state, or diagnostics.
- `ResponsesStreamTransport` obtains the model-specific value from `ApiKeyVaultPort.getForRequest(selection.profile.kind)`, builds `Authorization: Bearer <value>` immediately before `requestInStream`, then clears both local credential and authorization variables. It must not retain or expose either value.
- `NetworkKitStreamingGateway` posts JSON with `Accept: text/event-stream`, uses the OS trust store, and supplies no custom CA, client certificate, or TLS bypass.

### SSE and event boundary

- `Utf8SseDecoder` receives arbitrary `ArrayBuffer` chunks. TCP/network chunks are not frames: preserve incomplete UTF-8 code points and SSE lines until a blank-line frame terminator.
- Ignore comments and empty SSE fields. Split multi-line `data:` fields correctly. Provider payload text and HTTP-error bodies exist only long enough for `ResponsesEventDecoder` to map them.
- Event handling is closed: text deltas, reasoning start, search activity/sources, usage, `completed`, `cancelled`, and sanitized `failed`. Unknown event types may be reported only as a validated type token (maximum 120 `[A-Za-z0-9._-]` characters), then ignored.
- A successful HTTP status is 2xx. Data received before the status is buffered only within the transport limit; after the status settles, decode it only for 2xx responses. A 2xx close before `response.completed` is `interrupted`, not `completed`.

### Strict search degradation

- Normal requests always enable native search. The sole tool-free shape is a compatibility retry after the decoder emits `AppError { kind: 'searchUnsupported', code: 'web_search_unsupported' }`.
- `ChatOrchestrator.shouldRetryWithoutSearch()` must require all of: `run.webSearchEnabled`, no prior fallback, and that exact typed error kind. `retryWithoutSearch()` cancels the old request, retries once with `webSearchEnabled: false`, and adds the model kind to its in-memory `searchUnavailableModels` set.
- Do not persist `searchUnavailableModels` in RDB or Preferences. Authentication, timeout, rate limit, generic invalid request, and network failures never qualify for the retry.

## 4. Validation & Error Matrix

| Condition | Boundary result | Required behavior |
| --- | --- | --- |
| Invalid HTTPS base URL, model, effort, empty text without image, fifth image, or malformed Data URL | `AppError('invalidRequest', ..., false, stableCode)` from `ResponsesRequestBuilder` | Do not create a network request. |
| No selected-model credential | `authentication` / `credential_missing` | Do not start the stream; never reveal the missing or configured value. |
| HTTP 401/403, 408/504, 429, 4xx request failure, 5xx | `authentication`, `timeout`, `rateLimited`, `invalidRequest`, or `networkUnavailable` from `mapHttpStatus()` | Use safe copy and status-derived code only. |
| NetworkKit error code | `mapStreamFailure()` maps to a safe `AppError` | Discard native exception message/details. |
| Provider rejects `tools`, `tool_choice`, `include`, or explicitly says web search is unsupported | `searchUnsupported` only when `isExplicitWebSearchIncompatibility()` proves it | One tool-free retry; flag model unavailable for this process only. |
| Malformed JSON, unknown event, invalid URL/source/citation | No raw exception crosses the decoder; unsafe item is ignored | Preserve valid prior stream state. |
| Cancellation | `cancelled` once and request destroyed | Ignore all late callbacks. |
| 2xx stream ends before `response.completed` | `interrupted` / `stream_closed_early` | Preserve draft via checkpoint/finalization path; do not claim success. |

## 5. Good / Base / Bad Cases

- **Good:** a Terra request with one current normalized JPEG produces `input_text` plus one `input_image`, `reasoning.effort: 'high'`, search fields, `store: false`, and `/responses`. A `response.completed` emits usage (with non-negative integer token values) followed by `completed`.
- **Base:** a text-only Sol request sends no image parts. The model may choose not to search; this is a normal completed response, not a fallback.
- **Bad:** receive an `invalid_request_error` unrelated to `web_search`, then resend without tools. This can duplicate a paid request and hides a genuine request bug.
- **Bad:** mark the stream complete when `[DONE]` arrives or when `dataEnd` fires. These signals do not prove that `response.completed` was received.
- **Bad:** log `bodyText`, `Authorization`, a full SSE frame, an HTTP error payload, or an image Data URL while diagnosing a stream.

## 6. Tests Required

Update `entry/src/ohosTest/ets/test/StreamingContractCases.ets` for any wire or transport change. Assertions must cover:

- exact Sol/Terra model and every supported `ReasoningEffort`; endpoint is `/responses`; `store` is false and `stream` is true;
- normal search fields are exact, and they disappear only on the typed compatibility retry;
- zero through four current images work, historical images remain text-only, and invalid/oversized image data is rejected;
- every practical UTF-8 byte partition, multi-line SSE frames, comments, empty fields, and optional `[DONE]`;
- lifecycle, usage clamping, source URL normalization/deduplication, citation ranges, malformed/unknown events, cancellation, status ordering, pre-status limits, and close-before-completed;
- HTTP/NetworkKit/provider failures map to `AppError` without retaining a provider body; and
- `ChatOrchestratorContractCases.ets` proves the fallback is once-only, tool-specific, and process-local.

Run `.\scripts\build.ps1 -Task domainTests` after contract changes; run `.\scripts\build.ps1 -Task all` when ArkTS/infrastructure integration changes.

## 7. Wrong vs Correct

### Wrong

```ts
// Any 400 is treated as a search problem, and a TCP close is a success.
if (status === 400) {
  request.webSearchEnabled = false;
  await network.stream(request, observer);
}
onDataEnd(() => observer.onEvent({ kind: 'completed' }));
```

### Correct

```ts
// ChatOrchestrator.ets: retry only a decoded, explicit tool incompatibility.
if (run.webSearchEnabled && !run.searchFallbackUsed && error.kind === 'searchUnsupported') {
  await this.retryWithoutSearch(run);
  return;
}

// ResponsesStreamTransport.ets: completion is provider-authoritative.
if (!this.cancelled && !this.terminal) {
  this.fail(appError('interrupted', 'The connection ended before the response completed.', true, 'stream_closed_early'));
}
```
