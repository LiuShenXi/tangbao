# Backend and Infrastructure Layout

> Where Tangbao's client-side backend contracts live and which layer owns each boundary.

## 1. Scope / Trigger

- **Trigger:** adding/moving backend code, exposing a platform capability, adding a cross-layer contract, or deciding where a new test belongs.
- The app is a client-side HarmonyOS Stage app, so “backend” means its domain, application orchestration, and infrastructure adapter layers—not a server process.
- Keep platform Kit imports in infrastructure or entry/bootstrap wiring. Domain code is portable policy/types; pages/components consume application view state and actions.

## 2. Signatures

```text
entry/src/main/ets/
  domain/          # entities, policies, AppError, ports
  application/     # ChatOrchestrator, configuration, media draft services
  infrastructure/  # network, persistence, preferences, security, media Kit adapters
  entryability/    # lifecycle bootstrap
entry/src/ohosTest/ets/test/
  *ContractCases.ets and platform smoke tests
```

The primary dependency direction is:

```text
pages/components -> application -> domain ports/policies <- infrastructure adapters
                                     ^
                         ApplicationContainer composes implementations
```

## 3. Contracts

- `domain/chat/ChatEntities.ets`, `domain/ports/ChatPorts.ets`, and `domain/common/AppError.ets` contain stable typed contracts. They must not import HarmonyOS Kit modules.
- `application/chat/ChatOrchestrator.ets` owns request lifecycle, search fallback, state transitions, and checkpoint coordination. It accesses capabilities only through ports.
- `infrastructure/network/` owns Responses DTO fields, NetworkKit stream transport, UTF-8/SSE framing, and raw provider decoding. See [Responses Streaming](./responses-streaming.md).
- `infrastructure/persistence/` owns RDB, migrations, rows, attachment paths, and cleanup. See [RDB Persistence](./database-guidelines.md).
- `infrastructure/security/` owns Asset Store aliases/secrets; `infrastructure/preferences/` owns allowlisted non-secret settings. See [Secure Configuration](./secure-configuration.md).
- `infrastructure/media/` owns picker staging, Image Kit normalization, and request-time encoding. See [Media Lifecycle](./media-lifecycle.md).

## 4. Validation & Error Matrix

| Proposed code | Correct location | Boundary result |
| --- | --- | --- |
| A `ChatMessage`, `SearchSource`, `AppError`, or port interface | `domain/` | No Kit import; typed contract only. |
| A lifecycle reducer, turn creation, fallback, or composer ownership rule | `application/` | Depends on ports, not Kit implementation. |
| NetworkKit/RDB/Asset Store/Preferences/FileIO/Image Kit call | matching `infrastructure/` adapter | Map raw failure to a safe domain/application contract. |
| Raw Responses JSON field | `ResponsesEventDecoder.ets` or request wire field | Do not leak `unknown` into application/UI. |
| UI rendering/dialog code | `pages/` or `components/` | Do not access SQL/secret/header/provider body. |
| Contract fixture | closest `entry/src/ohosTest/ets/test/*ContractCases.ets` | Assert externally visible contract, not private Kit state. |

## 5. Good / Base / Bad Cases

- **Good:** add a new web-search event parser in `infrastructure/network/ResponsesEventDecoder.ets`, a closed `ResponseStreamEvent` field in domain, an orchestrator transition in application, and fixture assertions in `StreamingContractCases.ets`.
- **Base:** change a copy-only UI message in a page without moving service/network/persistence responsibility into the page.
- **Bad:** call `relationalStore.getRdbStore`, `asset.query`, or `http.createHttp()` directly from `ChatPage.ets`.
- **Bad:** place a Data URL on `ChatMessage` because the request builder needs it. Request-only payloads belong to the ephemeral port boundary.

## 6. Tests Required

- New domain policy/port: add a Node-compatible domain contract assertion and relevant ohosTest fixture.
- New adapter: add fake-backed `*ContractCases.ets` coverage and a `Platform*Smoke.test.ets` test when correctness depends on native Kit behavior.
- Cross-layer change: cover the adapter output and the application consumer; do not test only one side.
- Run `.\scripts\build.ps1 -Task domainTests` for contract changes and the quality gate in [Backend Quality](./quality-guidelines.md) for production integration.

## 7. Wrong vs Correct

### Wrong

```ts
// pages/ChatPage.ets
const store = await relationalStore.getRdbStore(context, config);
await store.executeSql('INSERT INTO messages ...');
```

### Correct

```ts
// Application code receives the port; the adapter retains the Kit import/SQL.
await this.repository.createStreamingTurn(session, user, assistant, attachments, ownerId);
```
