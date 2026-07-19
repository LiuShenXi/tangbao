# Diagnostics and Logging Exclusion Zones

> Keep Tangbao diagnostics useful without extending the lifetime of chat content, credentials, or provider payloads.

## 1. Scope / Trigger

- **Trigger:** adding a log, telemetry/diagnostic field, exception reporting, test fixture dump, build report, or release scan output.
- **Scope:** all `entry/src/main/ets` backend/infrastructure code, scripts, and test output. The current implementation intentionally has no production `console`/HiLog diagnostic call; new logging requires this contract.
- Logging is not a transport or persistence channel. The absence of logs never authorizes storing raw data “for debugging”.

## 2. Signatures

If a diagnostic facade is introduced, it must accept only an explicit safe event shape; do not pass `Error`, a request DTO, an SSE frame, or arbitrary `Object`.

```ts
type SafeDiagnostic = {
  phase: 'request' | 'stream' | 'search' | 'storage' | 'media' | 'settings';
  event: string;                 // bounded token, not user/provider text
  modelKind?: 'terra' | 'sol';
  status?: number;
  code?: string;
  durationMs?: number;
  byteCount?: number;
  eventType?: string;
};

function diagnostic(event: SafeDiagnostic): void;
```

Only sanitized `AppError.code`, HTTP status, model kind, byte count, duration, and validated provider event type are eligible values. The type is intentionally unable to carry message text, a header, or an attachment.

## 3. Contracts

- **Forbidden always:** API key/secret bytes, `Authorization` value, bearer value, Asset Store secret, Preferences file dump, Data URL/Base64, picker URI/absolute private path, raw request/response/SSE body, full user or assistant text, raw provider error body, stack trace, and screenshot/dump containing any of them.
- **Allowed when needed:** `ModelKind`, request lifecycle phase, safe event token, numeric HTTP status, safe `AppError.code`, total byte count, duration, and `safeEventType()` output.
- Do not log `ResponsesRequestBuilder.bodyText`; it contains message content and Data URLs. Do not log `ResponsesStreamTransport` headers or pre-status chunks; the transport intentionally does not retain headers.
- Do not interpolate an unknown exception into a string. Map it first under [Safe Error Boundaries](./error-handling.md), then emit only its safe fields if a diagnostic is truly required.
- Test fixtures may contain synthetic values, but tests/reports must not dump raw request bodies, scanner matches, connection profiles, or local build logs. Release reports publish category/count data only.

## 4. Validation & Error Matrix

| Proposed field/output | Decision | Required behavior |
| --- | --- | --- |
| `modelKind`, `http_429`, `durationMs`, `byteCount` | allowed | Bound/type-check before output. |
| Raw `Error.message`, `BusinessError.stack`, provider `error.message` | prohibited | Map to safe error kind/code; discard source text. |
| `Authorization`, API key, Asset Store record, Preferences dump | prohibited | Never construct/output it. |
| Request `bodyText`, user/assistant text, SSE frame, `data:image/...` | prohibited | Use only aggregate byte/event metadata. |
| Release scan finding | category/count only | `Invoke-ReleaseSecurityScan.ps1` must never print matching text. |
| Unknown event type | safe token from `safeEventType()` or omitted | Do not print payload. |

## 5. Good / Base / Bad Cases

- **Good:** `{ phase: 'stream', event: 'http_failure', modelKind: 'sol', status: 429, code: 'http_429', durationMs: 841 }`.
- **Base:** no production diagnostic is emitted; typed errors and contract tests remain the default observability path.
- **Bad:** `console.info(JSON.stringify(builtRequest))`, which serializes prompt text and Data URLs.
- **Bad:** `hilog.error(..., error.message)` from an Asset Store/Preferences/RDB catch block.
- **Bad:** write the security scanner's matching lines into `security-scan.txt` to make failures easier to triage.

## 6. Tests Required

- Add an automated source scan for any new diagnostic facade/callsite that rejects forbidden tokens or fields (`Authorization`, `api_key`, Base64/Data URL, raw body/error access).
- In streaming, security, Preferences, persistence, and media contract suites, seed synthetic raw-provider/native messages and assert final errors/diagnostics retain only safe kind/code/status values.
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
