# Secure Credentials and Non-secret Settings

> Executable separation between per-model credentials in Asset Store and ordinary settings in Preferences.

## 1. Scope / Trigger

- **Trigger:** adding a configuration field, changing service/model settings, changing credential behavior, or handling an Asset Store/Preferences failure.
- **Scope:** `entry/src/main/ets/infrastructure/security/AssetVaultPolicy.ets`, `ApiKeyVault.ets`, `infrastructure/preferences/PreferencePolicy.ets`, and `AppPreferences.ets`; callers use the ports in `domain/ports/ChatPorts.ets`.
- There are two independent model credentials, not one shared application key: Sol and Terra each keep a fixed Asset Store alias. Preferences holds only non-secret settings.

## 2. Signatures

```ts
interface ApiKeyVaultPort {
  has(modelKind: ModelKind): Promise<boolean>;
  set(modelKind: ModelKind, keyValue: string): Promise<void>;
  remove(modelKind: ModelKind): Promise<void>;
  getForRequest(modelKind: ModelKind): Promise<string | undefined>;
}

class AppSettingsRepository {
  load(): Promise<AppSettings>;
  loadForBootstrap(): Promise<BootstrapSettings>;
  saveBaseUrl(value: string): Promise<string>;
  saveEffort(modelKind: ModelKind, effort: ReasoningEffort): Promise<void>;
  saveEditableModelDetails(modelKind: ModelKind, modelId: string, displayName: string): Promise<void>;
  clearAll(): Promise<void>;
}
```

`aliasForModel('sol')` is `tangbao.api_key.sol`; `aliasForModel('terra')` is `tangbao.api_key.terra`. These fixed aliases appear in `domain/model/ModelProfile.ets` and `AssetVaultPolicy.ets`; callers must resolve key and model through the same `ModelProfile`.

## 3. Contracts

### Asset Store

- `ApiKeyVault` wraps `HarmonyAssetStoreGateway` and stores secrets with `Accessibility.DEVICE_FIRST_UNLOCKED` and `AuthType.NONE`. Do not set `Tag.IS_PERSISTENT` and do not declare `ohos.permission.STORE_PERSISTENT_DATA`: the local debug profile has `provisionEnable = false`, so persistent-after-uninstall storage is unavailable and attempts to use it make credential saves fail.
- Normal Asset Store records remain available across routine process restarts and local overwrite installs. This is the supported release workflow for the single-user personal-phone product; “reset all configuration” must explicitly remove both aliases. Uninstall retention is neither requested nor claimed.
- `has()` is an attribute-only query (`RETURN_TYPE: ATTRIBUTES`, `RETURN_LIMIT: 1`); it must not request plaintext just to show “configured”. There is no persistence-attribute migration path.
- `getForRequest()` is the only API that may decode a secret. It is called inside the stream transport, held only while constructing the Authorization header, and is cleared immediately after dispatch.
- Onboarding and bootstrap require at least one independently verified/stored model credential. Empty optional model fields are not written; each configured profile remains bound to its own alias.
- `set()` rejects empty values, attempts update, adds on not-found, and handles the update/add duplicate race with one final update. `remove()` is idempotent for an absent alias.
- Never add list/browse/export/import credential APIs, an RDB mirror, a Preferences shadow field, AppStorage/view-state secret, or a log statement containing a key.

### Preferences

- `AppPreferences` owns the single `tangbao.settings` Preferences file. Every write goes through `AppSettingsRepository.persist()` and `flush()`.
- The only allowed keys are `service_base_url`, `onboarding_complete`, `last_model_kind`, `terra_effort`, `sol_effort`, `terra_model_id`, `terra_display_name`, `sol_model_id`, and `sol_display_name` (`SETTINGS_KEYS`). Do not add a credential-like field.
- `saveBaseUrl()` uses `normalizeBaseUrl()` and persists a strict HTTPS URL only. `load()` falls back to `DEFAULT_SERVICE_BASE_URL` for invalid old data; `loadForBootstrap()` separately reports whether a strict persisted URL exists.
- Model ID and display name are trimmed, control-character-free, and bounded at 128 and 64 characters. Effort must be `medium`, `high`, or `xhigh`.
- `clearAll()` clears non-secret Preferences only. It does not remove either Asset Store alias; credential reset is explicit and per configuration action.

## 4. Validation & Error Matrix

| Condition | Result | Required behavior |
| --- | --- | --- |
| Empty credential | `VaultFailure(AppError invalidRequest / credential_empty)` | Do not call Asset Store with it. |
| Asset absent during `has`/`getForRequest`/`remove` | false, `undefined`, or successful no-op | Treat as ordinary unconfigured/idempotent state. |
| Process restart or local overwrite install after a successful save | each saved alias remains queryable | Route directly to chat when non-secret bootstrap settings are valid and at least one alias exists. |
| A build attempts `IS_PERSISTENT` without a provisioned persistent-data profile | credential save fails safely | Remove the attribute and permission; do not fall back to Preferences/RDB or ask the user to keep re-entering secrets. |
| Asset access denied, device locked, service unavailable, invalid argument, or unknown platform error | `VaultFailure` with sanitized `AppError` | Preserve only stable kind/code/user-safe copy; drop native message and bytes. |
| Invalid URL | `PreferencesFailure('invalid_base_url')` | Do not write or flush a malformed/non-HTTPS endpoint. |
| Invalid model text or effort | `PreferencesFailure('invalid_model_metadata')` | Keep last valid persisted value. |
| Any preferences instance/load/read/write/flush failure | `PreferencesFailure('storage_failure')` | Do not expose a platform exception string. |
| Request asks wrong model credential | resolve alias from `selection.profile.kind` | Never substitute Sol for Terra or vice versa. |

## 5. Good / Base / Bad Cases

- **Good:** Settings saves `https://api.example.com/v1`, `sol_effort: 'xhigh'`, and a display name, flushes, then a process restart still lets a Sol stream retrieve only `tangbao.api_key.sol` at request time.
- **Base:** a fresh install has no aliases and defaults to Terra/medium settings; the UI may say both credentials are unconfigured without querying secret bytes.
- **Bad:** save `{ api_key: value }` in `tangbao.settings` to simplify SettingsPage initialization.
- **Bad:** copy the Terra alias/key into the Sol profile or report a raw `BusinessError.message` to users/logs.
- **Bad:** make “clear chat history” erase Asset Store records. Conversation cleanup and credential reset have different user intent.
- **Bad:** add `IS_PERSISTENT`/`STORE_PERSISTENT_DATA` to a locally provision-disabled build, or read and rewrite a secret merely to change storage metadata.

## 6. Tests Required

Update `entry/src/ohosTest/ets/test/InfrastructureContractCases.ets` whenever either store contract changes. Assertions must cover:

- the two fixed aliases, normal Asset Store add attributes with no persistent-after-uninstall flag/permission, `has()` using attributes rather than secret retrieval, update/add race handling, and idempotent removal;
- each mapped Asset Store code produces a safe `VaultFailure` without raw exception details;
- only the `SETTINGS_KEYS` values round-trip, writes flush, invalid stored URLs fall back safely, and `loadForBootstrap()` distinguishes a default from a saved valid URL;
- invalid URL, effort, model ID, and display name never persist; and
- all Preferences Kit access paths, including lazy `getPreferences`, become `PreferencesFailure('storage_failure')`.

Keep `PlatformSecuritySmoke.test.ets` for a native isolated Asset Store/Preferences round-trip and explicit cleanup. The physical-device checklist must force-stop/relaunch and perform a local overwrite install after onboarding. Run `.\scripts\build.ps1 -Task domainTests` after a contract change.

## 7. Wrong vs Correct

### Wrong

```ts
await preferences.put('api_key', keyValue);
await vault.set('terra', keyValue); // Sol silently uses Terra's secret later
console.info('Saved key: ' + keyValue);
```

### Correct

```ts
// The profile owns the fixed alias; Preferences persists only safe metadata.
await vault.set(selection.profile.kind, keyValue);
await settings.saveEffort(selection.profile.kind, selection.effort);

// Presence check never asks Asset Store for plaintext.
const configured = await vault.has('sol');
```
