# Legacy Direct Responses Streaming and Search Compatibility

> Executable network contract for Tangbao's only provider protocol: OpenAI Responses-compatible SSE.

> **Status:** Legacy reference only. The active mobile chat path uses the durable relay described in [Relay Delivery, Authentication, and Recovery](./relay-delivery.md). Do not reintroduce this direct upstream transport as a relay outage, sign-in, or recovery fallback.

## 1. Scope / Trigger

- **Trigger:** a change to request construction, SSE framing/decoding, model credentials on a request, or web-search behavior crosses the domain, infrastructure, and chat-orchestration layers.
- **Scope:** `entry/src/main/ets/infrastructure/network/ResponsesRequestBuilder.ets`, `ResponsesStreamTransport.ets`, `Utf8SseDecoder.ets`, `ResponsesEventDecoder.ets`, `NetworkKitStreamingAdapter.ets`, and the caller path in `application/chat/ChatOrchestrator.ets`.
- Tangbao supports the Responses endpoint only. Do not add a Chat Completions branch, provider registry, background-response retrieval, or a raw-JSON escape hatch.
- The normal authoritative completion signal is a decoded `response.completed`. On a clean 2xx close only, a previously decoded and validated `response.output_text.done` may serve as the compatibility terminal signal for NetworkKit/device combinations that omit the trailing completion frame. A `[DONE]` frame is optional and can never do this.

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
- History is selected through `selectLatestTwelveTurns()`. Historical user content uses `input_text`; historical assistant content uses `output_text`, exactly matching the Responses role/content contract. At most four current images may be sent as `input_image` parts with `detail: 'auto'`; historical images never re-enter a request.
- The request only accepts `data:image/png`, `data:image/jpeg`, or `data:image/webp` Base64 URLs that pass `isSafeImageDataUrl()` (32 bytes through 12 MiB of text). Data URLs are request-ephemeral; they are not part of `ChatMessage`, `Attachment`, Preferences, RDB, UI state, or diagnostics.
- `ResponsesStreamTransport` obtains the model-specific value from `ApiKeyVaultPort.getForRequest(selection.profile.kind)`, builds `Authorization: Bearer <value>` immediately before `requestInStream`, then clears both local credential and authorization variables. It must not retain or expose either value.
- `NetworkKitStreamingGateway` posts JSON with `Accept: text/event-stream`, uses the OS trust store, and supplies no custom CA, client certificate, or TLS bypass.
- `requestInStream` uses a 60-second connect/first-header timeout and a 300-second read timeout. The compatible provider may begin model work before returning headers; nova 14 produced `2300028` for ordinary text at the former 20-second boundary, so a shorter first-header window is not compatible with this endpoint. Both limits remain finite.

### SSE and event boundary

- `Utf8SseDecoder` receives arbitrary `ArrayBuffer` chunks. TCP/network chunks are not frames: preserve incomplete UTF-8 code points and SSE lines until a blank-line frame terminator.
- Ignore comments and empty SSE fields. Split multi-line `data:` fields correctly. Provider payload text and HTTP-error bodies exist only long enough for `ResponsesEventDecoder` to map them.
- Event handling is closed: text deltas, reasoning start, search activity/sources, usage, `completed`, `cancelled`, and sanitized `failed`. Unknown event types may be reported only as a validated type token (maximum 120 `[A-Za-z0-9._-]` characters), then ignored.
- A successful HTTP status is 2xx. On API-23/24 devices, NetworkKit may deliver `dataReceive` callbacks while the `requestInStream()` status promise remains pending until `dataEnd`. Before a typed `response.created` / `response.in_progress` lifecycle event is decoded, raw data stays bounded at 2,048 chunks and 8 MiB and typed events remain status-gated. Once that lifecycle event validates the Responses stream, forward non-terminal typed events (`textDelta`, reasoning/search activity, sources) immediately so the UI can stream; keep every terminal-frame event (`usage`, `completed`, `failed`) deferred until a confirmed 2xx status. A compatibility stream with no lifecycle event releases its decoded events only after 2xx and never reparses/replays the queued bytes.
- `response.output_text.done` sets a transport-only `outputTextDone` marker. If no prior text delta was received and its `text` field is non-empty, emit that text exactly once. A clean 2xx close may complete only when this marker was seen; otherwise a close before `response.completed` is `interrupted`.

### Strict search degradation

- Normal requests always enable native search. The sole tool-free shape is a compatibility retry after the decoder emits `AppError { kind: 'searchUnsupported', code: 'web_search_unsupported' }`.
- `ChatOrchestrator.shouldRetryWithoutSearch()` must require all of: `run.webSearchEnabled`, no prior fallback, and that exact typed error kind. `retryWithoutSearch()` cancels the old request, retries once with `webSearchEnabled: false`, and adds the model kind to its in-memory `searchUnavailableModels` set.
- Do not persist `searchUnavailableModels` in RDB or Preferences. Authentication, timeout, rate limit, generic invalid request, and network failures never qualify for the retry.

## 4. Validation & Error Matrix

| Condition | Boundary result | Required behavior |
| --- | --- | --- |
| Invalid HTTPS base URL, model, effort, empty text without image, fifth image, or malformed Data URL | `AppError('invalidRequest', ..., false, stableCode)` from `ResponsesRequestBuilder` | Do not create a network request. |
| No selected-model credential | `authentication` / `credential_missing` | Do not start the stream; never reveal the missing or configured value. |
| HTTP 401/403, 408/504, 429, 413/other request failure, 5xx | `authentication`, `timeout`, `rateLimited`, `invalidRequest`, or `networkUnavailable` from `mapHttpStatus()` | Map 413 to `invalidRequest/http_413`; use safe copy and status-derived code only. |
| Unknown HTTP status or native request-start exception | `unknown` with a stable code | Never misreport an unclassified failure as device connectivity loss. |
| NetworkKit error code | `mapStreamFailure()` maps to a safe `AppError` | Discard native exception message/details. |
| No HTTP status within 60 seconds | `timeout/network_timeout` | Finalize the failed row with retry; do not leave “准备中” indefinitely. |
| Plain-object/string-code NetworkKit `BusinessError` | structurally extract only integer `code`; map upload/max-size/memory/read failures separately | Do not require `instanceof Error` or log the native message. |
| Provider rejects `tools`, `tool_choice`, `include`, or explicitly says web search is unsupported | `searchUnsupported` only when `isExplicitWebSearchIncompatibility()` proves it | One tool-free retry; flag model unavailable for this process only. |
| Malformed JSON, unknown event, invalid URL/source/citation | No raw exception crosses the decoder; unsafe item is ignored | Preserve valid prior stream state. |
| Cancellation | `cancelled` once and request destroyed | Ignore all late callbacks. |
| More than 2,048 chunks or 8 MiB arrive before HTTP status | `networkUnavailable` / `pre_status_overflow` | Cancel safely; never buffer without a bound. |
| Valid `response.created` / `response.in_progress` then text deltas arrive while status is pending | typed non-terminal events | Publish live deltas immediately; do not wait for `dataEnd` or synthesize a post-completion typewriter replay. |
| No lifecycle event arrives before status | bounded raw prefix plus typed compatibility events | Release once only after 2xx; on non-2xx emit only the sanitized HTTP/provider failure. |
| 2xx stream closes after validated `response.output_text.done`, without trailing `response.completed` | `completed` compatibility path | Preserve final text once; never infer completion from `[DONE]` or raw `dataEnd`. |
| 2xx stream ends before both completion signals | `interrupted` / `stream_closed_early` | Preserve draft via checkpoint/finalization path; do not claim success. |

## 5. Good / Base / Bad Cases

- **Good:** a Terra request with one current normalized JPEG produces `input_text` plus one `input_image`, `reasoning.effort: 'high'`, search fields, `store: false`, and `/responses`. A normal `response.completed` emits usage (with non-negative integer token values) followed by `completed`; a clean-close compatibility stream may instead finish only after `response.output_text.done`.
- **Good:** `response.created` and two real text delta frames arrive before NetworkKit resolves the HTTP status. The two deltas reach `ChatOrchestrator` immediately, while usage/completion remain deferred until status 200.
- **Base:** a text-only Sol request sends no image parts. The model may choose not to search; this is a normal completed response, not a fallback.
- **Bad:** receive an `invalid_request_error` unrelated to `web_search`, then resend without tools. This can duplicate a paid request and hides a genuine request bug.
- **Bad:** encode assistant history as `input_text`; the first request works, then the second request fails only after assistant history exists.
- **Bad:** cap pre-status delivery at an arbitrary small chunk count such as 16; NetworkKit chunk boundaries are not SSE event boundaries and a valid response can exceed it before status settles.
- **Bad:** hold every valid SSE delta until `requestInStream()` resolves; on affected devices that promise resolves only at `dataEnd`, producing a final-only answer despite a real streamed response.
- **Bad:** mark the stream complete when `[DONE]` arrives or merely when `dataEnd` fires. Neither signal proves that final output text was received.
- **Bad:** log `bodyText`, `Authorization`, a full SSE frame, an HTTP error payload, or an image Data URL while diagnosing a stream.
- **Good:** production-safe diagnostics use the fixed `TangbaoNetwork` tag and only `stage=request_build`, `stage=request_start`, `stage=http_status`, or `stage=request_start_failed` plus a public stable/status code. They never include URL, prompt, request body/size, credential, image bytes, raw provider body, or answer text.

## 6. Tests Required

Update `entry/src/ohosTest/ets/test/StreamingContractCases.ets` for any wire or transport change. Assertions must cover:

- exact Sol/Terra model and every supported `ReasoningEffort`; endpoint is `/responses`; `store` is false and `stream` is true;
- every historical user part is `input_text`, every historical assistant part is `output_text`, and the current user part is `input_text`;
- normal search fields are exact, and they disappear only on the typed compatibility retry;
- zero through four current images work, historical images remain text-only, and invalid/oversized image data is rejected;
- every practical UTF-8 byte partition, multi-line SSE frames, comments, empty fields, and optional `[DONE]`;
- lifecycle, usage clamping, source URL normalization/deduplication, citation ranges, malformed/unknown events, cancellation, status ordering, live non-terminal delivery before a delayed status, terminal status gating, a no-lifecycle compatibility stream delivered exactly once, more than 16 valid pre-status chunks, bounded overflow, `output_text.done` full-text fallback, compatible clean close, and close-before-both-terminal-signals;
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

// ResponsesStreamTransport.ets: real deltas may pass after a typed lifecycle,
// but terminal events remain status-gated.
if (event.kind === 'started') {
  this.providerLifecycleValidated = true;
  this.emit(event);
} else if (event.kind === 'completed' || event.kind === 'failed') {
  this.deferredStatusEvents.push(event);
} else if (this.providerLifecycleValidated) {
  this.emit(event);
} else {
  this.unvalidatedEvents.push(event);
}
```
