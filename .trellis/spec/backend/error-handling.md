# Safe Error Boundaries

> Convert platform and provider failures into stable, user-safe errors before they cross an infrastructure boundary.

## 1. Scope / Trigger

- **Trigger:** adding a failure path, catching a Kit/provider exception, mapping HTTP/SSE errors, or rendering/retrying a backend failure.
- **Scope:** `domain/common/AppError.ets`, the network, persistence, preferences, security, and media adapters under `entry/src/main/ets/infrastructure/`, plus the application mapper/callers.
- Raw `Error`, `BusinessError`, provider response body, stack trace, authorization value, secret, Data URL, picker URI, and full response text are boundary-local implementation details, not application data.

## 2. Signatures

```ts
type AppErrorKind =
  | 'networkUnavailable' | 'timeout' | 'authentication' | 'rateLimited'
  | 'invalidRequest' | 'searchUnsupported' | 'interrupted' | 'storageFailure'
  | 'cancelled' | 'unknown';

interface AppError {
  kind: AppErrorKind;
  message: string;       // short user-safe copy
  retryable: boolean;
  code?: string;         // optional non-sensitive diagnostic token
}

function appError(kind: AppErrorKind, message: string, retryable: boolean, code?: string): AppError;
```

Infrastructure-specific errors retain only a stable discriminator: `VaultFailure.error`, `PreferencesFailure.code`, `PersistenceFailure.code`, and `MediaFailure.code`. `ResponseStreamEvent.error` and `RequestState.error` are always `AppError`, never a native exception.

## 3. Contracts

- Construct user-visible errors with `appError()` or the dedicated safe failure class. `message` is application-selected copy; `code` is a short safe token such as `http_429`, `credential_missing`, or `web_search_unsupported`.
- `ResponsesEventDecoder.decodeErrorPayload()` may inspect a raw body transiently but must return only a mapped `AppError`. `mapHttpStatus()` and `mapStreamFailure()` follow the same rule.
- `AssetVaultPolicy.sanitizeAssetFailure()`, `AppSettingsRepository`/`HarmonyPreferenceStore`, and `TangbaoDatabase` catch platform failures and discard native message/details. RDB rows and attachment paths are validated before mapping.
- Expected control flow is not an exceptional provider leak: cancellation emits `cancelled`; a 2xx close before `response.completed` is `interrupted`; explicit search incompatibility is `searchUnsupported` and is eligible for the one controlled fallback.
- Catch narrowly at platform, file, RDB, Asset Store, Preferences, and NetworkKit boundaries. Clean-up `catch (_) {}` is allowed only when the original safe result is already decided and the cleanup cannot change it; it must never swallow the primary operation's failure.
- No page or UI component should infer behavior by matching foreign/provider error text. It receives a typed error/kind and selects UI copy from that category.

## 4. Validation & Error Matrix

| Source | Accepted mapping | Must not escape |
| --- | --- | --- |
| HTTP 401/403, timeout status, 429, invalid 4xx, 5xx | `authentication`, `timeout`, `rateLimited`, `invalidRequest`, `networkUnavailable` | headers/body/provider wording |
| Provider search incompatibility proven by code/parameter/limited transient message | `searchUnsupported` / `web_search_unsupported` | arbitrary provider message or tool payload |
| NetworkKit exception | `mapStreamFailure()` result | native code/message object |
| Asset Store exception | `VaultFailure(sanitized AppError)` | secret bytes, alias-query detail, raw exception |
| Preferences Kit exception | `PreferencesFailure('storage_failure')` | raw storage exception |
| RDB/native row/result error | `PersistenceFailure` stable code | SQL implementation details, ResultSet state |
| Media/codec/picker exception | `MediaFailure` stable code | URI, original filename, decoded bytes |
| Unknown/malformed SSE payload | ignored safe event or `unknown` where terminal | parser exception/raw frame |

## 5. Good / Base / Bad Cases

- **Good:** a 429 maps to `{ kind: 'rateLimited', retryable: true, code: 'http_429' }`; the UI can offer a retry without knowing a provider body.
- **Good:** a failed file cleanup is swallowed only after its retry row has committed; the durable queue remains the recovery path.
- **Base:** an absent Asset Store alias returns `undefined` from `getForRequest()` and becomes the safe `credential_missing` stream failure.
- **Bad:** `catch (error) { return appError('unknown', error.message, true); }`. The message may contain a secret, endpoint details, or provider response.
- **Bad:** use `error.message.includes('web_search')` outside the decoder to decide a retry, or throw a raw `BusinessError` into a page.

## 6. Tests Required

For any new error source, add/extend the closest contract suite:

- `StreamingContractCases.ets`: HTTP/NetworkKit/provider mappings, malformed error payloads, no response-body propagation, and strict search fallback classification;
- `InfrastructureContractCases.ets`: Asset Store and Preferences sanitization, including lazy Preferences load failure;
- `PersistenceContractCases.ets`: malformed rows/path errors, migration failures, and native storage reduction;
- `MediaContractCases.ets`: picker/codec/storage failures with staged-file cleanup; and
- `ChatOrchestratorContractCases.ets`: retryability and terminal state transitions use `AppError.kind`, not string matching.

Assertions must compare the stable `kind`, `retryable`, and code where applicable, and explicitly assert that test raw messages/body markers are absent. Run `.\scripts\build.ps1 -Task domainTests`.

## 7. Wrong vs Correct

### Wrong

```ts
catch (error) {
  // A provider error can contain credentials, request data, or internal details.
  observer.onEvent({ kind: 'failed', error: appError('unknown', error.message, true) });
}
```

### Correct

```ts
catch (error) {
  // The native object is inspected only for allowed codes, then discarded.
  observer.onEvent({ kind: 'failed', error: mapStreamFailure(error) });
}
```
