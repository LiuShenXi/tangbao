# Phase B verification record

Date: 2026-07-19

## Dependency decision

- Installed `@cangjie-tpc/markdown_hybrid` exactly at `1.3.6` from the official
  OHPM registry. `ohpm list` in `entry/` reports that exact version.
- The package is an Apache-2.0 bytecode HAR and requires
  `app.products[].buildOption.strictMode.useNormalizedOHMUrl: true`; the
  project enables that official build requirement.
- Did **not** install `@lyb/media-preview`. Although registry metadata reports
  Apache-2.0 and a 1.3.x release, its API 23/24 full-screen gesture behavior
  has not been manually validated. Future image work uses a replaceable native
  ArkUI preview fallback unless that validation succeeds.
- No Cube Chat source, assets, or UI copy was used in Phase B. No Cube Chat
  notice entry is needed yet.

## Build evidence

Command:

```powershell
.\scripts\build.ps1 -Task all -DevEcoStudioHome 'C:\Program Files\Huawei\DevEco Studio'
```

Result: completed OHPM install, clean, ArkTS compilation, and unsigned HAP/App
packaging with `BUILD SUCCESSFUL` (final run: 18.666 seconds).

Non-blocking dependency warnings retained for later package review:

1. Markdown Hybrid contributes a `page_show` string resource name that collides
   with the merged project resource namespace; the package declaration wins.
   The Phase B shell does not use that resource.
2. The third-party bytecode HAR is not obfuscated by the current build. This is
   reported by Hvigor and must be accepted or revisited before a release build.

## Emulator evidence

Target: `127.0.0.1:5555` (HDC 3.2.0d)

The unsigned HAP at
`entry/build/default/outputs/default/app/entry-default.hap` installed with
`install bundle successfully`, then launched with:

```powershell
hdc -t 127.0.0.1:5555 shell aa start -a EntryAbility -b com.monas.tangbao
```

The ability manager reported a foreground mission for
`com.monas.tangbao:entry:EntryAbility`. A sanitized emulator screenshot was
captured only under ignored `build/verification/` during validation and was not
committed. It confirmed the default onboarding route. One clipped helper line
was found during that inspection and changed to a wrapping column before the
final clean build/install.

## Scope and platform limitations

- The shell intentionally performs no network call, configuration persistence,
  key access, database work, media work, or real chat action.
- System color mode and font-size scale are read from the Ability configuration
  and drive the shell palette/type scaling. The API 23/24 SDK exposes no
  reliable reduced-motion configuration field, so the Settings placeholder has
  a local non-persistent switch that verifies the static ribbon fallback.
- Device evidence is from the requested emulator target, not a nova 14 device.

## Reviewer follow-up

- The entry ability initially lacked its launcher skill declaration. Added the
  standard `entity.system.home` entity and `ohos.want.action.home` action in
  `entry/src/main/module.json5`, so the app is discoverable from the system
  launcher as well as startable by its explicit ability name.
- Re-ran `scripts/build.ps1 -Task all` with DevEco Studio 6.1.1.290 after the
  correction. OHPM installation, clean, ArkTS compilation, and unsigned
  HAP/App packaging completed successfully. The existing Markdown Hybrid
  `page_show` resource-collision and bytecode-HAR obfuscation warnings remain
  documented above; no source, code, or runtime behavior in this shell uses
  the colliding resource.
- Installed `entry-default.hap` on `127.0.0.1:5555` and launched
  `EntryAbility` successfully. `bm dump` confirms API 23 compatibility/API 24
  target plus the installed home skill, and launcher logs list `糖包` as the
  launcher ability. A current sanitized onboarding screenshot was inspected
  under ignored `build/verification/`; it is intentionally not tracked.
