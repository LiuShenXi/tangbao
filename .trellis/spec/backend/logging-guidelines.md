# Diagnostics and Logging Exclusion Zones

> Keep Tangbao diagnostics useful without extending the lifetime of chat content, credentials, or provider payloads.

## 1. Scope / Trigger

- **Trigger:** adding a log, telemetry/diagnostic field, exception reporting, test fixture dump, build report, or release scan output.
- **Scope:** all `entry/src/main/ets` backend/infrastructure code, `relay/src/logging.ts`, scripts, and test output. The client has no production `console` logging; its recovery HiLog calls use only a fixed `TangbaoRelay` stage token plus bounded state/sequence/count fields. Relay logging requires the same safe-field contract.
- Logging is not a transport or persistence channel. The absence of logs never authorizes storing raw data “for debugging”.

## 2. Signatures

If a diagnostic facade is introduced, it must accept only an explicit safe event shape; do not pass `Error`, a request DTO, an SSE frame, or arbitrary `Object`.

```ts
type SafeDiagnostic = {
  phase: 'request' | 'stream' | 'search' | 'storage' | 'media' | 'settings';
  event: string;                 // bounded token, not user/provider text
  modelKind?: 'terra' | 'sol' | 'grok';
  status?: number;
  code?: string;
  durationMs?: number;
  byteCount?: number;
  eventType?: string;
};

function diagnostic(event: SafeDiagnostic): void;
```

The relay's `SafeDiagnostic` uses a closed event set. Its worker aggregates may additionally carry `terminalStatus: 'completed' | 'failed' | 'cancelled'` and a bounded `eventCount`; their last event type is one of the normalized relay event names, never a provider-supplied string.

Only sanitized `AppError.code`, HTTP status, model kind, byte/count values, terminal state, bounded worker timing milestones, and validated provider event type are eligible values. The type is intentionally unable to carry message text, a header, or an attachment.

## 3. Contracts

- **Forbidden always:** API key/secret bytes, `Authorization` value, bearer value, Asset Store secret, Preferences file dump, Data URL/Base64, picker URI/absolute private path, raw request/response/SSE body, full user or assistant text, raw provider error body, stack trace, and screenshot/dump containing any of them.
- **Allowed when needed:** `ModelKind`, request lifecycle phase, safe event token, numeric HTTP status, safe `AppError.code`, total byte count, duration, and `safeEventType()` output.
- Do not log `ResponsesRequestBuilder.bodyText`; it contains message content and Data URLs. Do not log `ResponsesStreamTransport` headers or pre-status chunks; the transport intentionally does not retain headers.
- Do not interpolate an unknown exception into a string. Map it first under [Safe Error Boundaries](./error-handling.md), then emit only its safe fields if a diagnostic is truly required.
- A lease-monitor database rejection is diagnostic evidence, not permission to abort an open upstream stream. Emit at most one `job_monitor_failed` event with a fixed safe code; terminal aggregates are projected through the closed logger shape before JSON serialization.
- Client recovery logs may emit only fixed `stage=` values plus `RelayJobState`, sequence, or count. They must not interpolate a job id, URL, message, exception, access/refresh value, or relay response body.
- Test fixtures may contain synthetic values, but tests/reports must not dump raw request bodies, scanner matches, connection profiles, or local build logs. Release reports publish category/count data only.

## 4. Validation & Error Matrix

| Proposed field/output | Decision | Required behavior |
| --- | --- | --- |
| `modelKind`, `http_429`, bounded worker milestone, `durationMs`, `byteCount` | allowed | Bound/type-check before output. |
| Raw `Error.message`, `BusinessError.stack`, provider `error.message` | prohibited | Map to safe error kind/code; discard source text. |
| `Authorization`, API key, Asset Store record, Preferences dump | prohibited | Never construct/output it. |
| Request `bodyText`, user/assistant text, SSE frame, `data:image/...` | prohibited | Use only aggregate byte/event metadata. |
| Release scan finding | category/count only | `Invoke-ReleaseSecurityScan.ps1` must never print matching text. |
| Unknown event type | safe token from `safeEventType()` or omitted | Do not print payload. |
| Relay lease monitor query rejects | fixed `job_monitor_failed` / `lease_monitor_failed` aggregate | Keep the upstream stream alive; never serialize the query error. |
| Relay terminal aggregate | status, safe code, duration, count, normalized last type | Rebuild from the allowlist; discard extra object fields such as body, URL, or headers. |

## 5. Good / Base / Bad Cases

- **Good:** `{ phase: 'stream', event: 'http_failure', modelKind: 'sol', status: 429, code: 'http_429', durationMs: 841 }`.
- **Base:** client recovery emits only a fixed stage/count marker; typed errors and contract tests remain the default observability path.
- **Bad:** `console.info(JSON.stringify(builtRequest))`, which serializes prompt text and Data URLs.
- **Bad:** `hilog.error(..., error.message)` from an Asset Store/Preferences/RDB catch block.
- **Bad:** write the security scanner's matching lines into `security-scan.txt` to make failures easier to triage.
- **Bad:** catch a lease-monitor error and abort an otherwise healthy provider stream, then label it a generic network failure.

## 6. Tests Required

- Add an automated source scan for any new diagnostic facade/callsite that rejects forbidden tokens or fields (`Authorization`, `api_key`, Base64/Data URL, raw body/error access).
- In streaming, security, Preferences, persistence, and media contract suites, seed synthetic raw-provider/native messages and assert final errors/diagnostics retain only safe kind/code/status values.
- `relay/test/unit/logging.test.ts` must pass an object carrying synthetic raw body/URL/header fields and assert JSON output retains only the allowlisted terminal aggregate. `relay/test/unit/worker-service.test.ts` must prove a first monitor-query failure does not abort a 61-second fixture stream.
- Run `.\scripts\Invoke-ReleaseSecurityScan.ps1` before release; assert its report has category/count summaries and no matched content.
- Run `.\scripts\build.ps1 -Task domainTests` after changing test diagnostics and `.\scripts\build.ps1 -Task all` for production ArkTS/script integration.

## 7. Wrong vs Correct

### Wrong

```ts
console.info('request=' + built.bodyText + ', auth=' + authorization);
console.error(providerError.message);
```

### Correct

```ts
diagnostic({
  phase: 'stream', event: 'failed', modelKind: selection.profile.kind,
  status: 429, code: 'http_429', durationMs: elapsedMs
});
```
