# Phase D1-D2 security and Preferences verification

Date: 2026-07-19

## Delivered boundary

- `@kit.AssetStoreKit` is used only by the native `ApiKeyVault` adapter.
  The adapter supports fixed Sol/Terra identities, attribute-only presence
  checks, update-first writes with add-on-not-found and duplicate-race retry,
  request-boundary plaintext reads, and idempotent removal.
- Asset records specify `DEVICE_FIRST_UNLOCKED`, use no persistent-after-
  uninstall attribute, and require no persistent-data permission.
- `@kit.ArkData` Preferences are cached per injected application context and
  flushed after writes. The declared setting keys cover only URL/onboarding/
  model choice/effort/editable model metadata.
- Base URLs are trimmed/canonicalized and must be HTTPS roots without account
  details, query, or fragment. Invalid persisted values fall back to the
  bundled HTTPS default rather than becoming a request root.
- `EntryAbility` initializes an application container and exports only safe
  bootstrap flags and non-sensitive settings through `AppStorage`.

## Automated evidence

```powershell
.\scripts\build.ps1 -Task domainTests -DevEcoStudioHome 'C:\Program Files\Huawei\DevEco Studio'
```

Result: 13 local cases passed (the prior eight domain cases plus five vault/
Preferences cases), and the official `entry@ohosTest` HAP compiled successfully.
The new cases cover attributes-only presence checks, fixed-alias behavior,
update/add race recovery, idempotent removal, sanitized errors, strict HTTPS
validation, stored-value fallback, model settings round trips, and flushes.

```powershell
.\scripts\build.ps1 -Task clean -DevEcoStudioHome 'C:\Program Files\Huawei\DevEco Studio'
.\scripts\build.ps1 -Task assembleApp -DevEcoStudioHome 'C:\Program Files\Huawei\DevEco Studio'
```

Result: clean production unsigned packaging completed successfully.

## Emulator evidence and limitation

Target `127.0.0.1:5555` was online. The rebuilt production HAP installed and
`EntryAbility` launched successfully; the process was present after launch.

The temporary-alias Asset Store/Preferences smoke is compiled into the official
`entry@ohosTest` HAP and is excluded from release UI. It could not execute on
this emulator because the device rejected the generated test HAP with
`9568267: install entry already exist`; consequently `aa test` reported that
the `entry_test` module was not found. No test alias or test Preferences file
was created on the emulator, and no workaround that could replace user app data
was attempted.

## Deferred

RDB schema/repositories and attachment persistence are intentionally deferred
to the separate D3 implementation slice.
