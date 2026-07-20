# Tangbao Frontend / ArkUI Code-Spec

Tangbao is a single-module HarmonyOS phone application written in ArkTS and ArkUI. The frontend is not a web or React application: pages render typed application projections and send typed commands; platform services, storage rows, request payloads, and credentials stay outside the view layer.

## Status

| Guide | Status | Primary implementation anchors |
| --- | --- | --- |
| [Directory Structure](./directory-structure.md) | Current | `entry/src/main/ets/pages`, `components`, `application` |
| [Component Guidelines](./component-guidelines.md) | Current | `ChatPage`, chat components, Markdown and sources |
| [Hook Guidelines](./hook-guidelines.md) | N/A by design | ArkUI lifecycle/state replaces React hooks |
| [State Management](./state-management.md) | Current | `ChatOrchestrator`, configuration service, AppStorage boundary |
| [Quality Guidelines](./quality-guidelines.md) | Current | contract cases and HarmonyOS smoke suites |
| [Type Safety](./type-safety.md) | Current | ArkTS declarations and SDK interop boundaries |

## Frontend Contract

- `Index` owns routing and consumes only namespaced bootstrap/system values from `AppStorage`.
- `ChatPage` owns visual-local state and is the sole subscriber to the injected `ChatOrchestrator`; it never reads a repository, vault, raw Responses event, or credential.
- `ChatOrchestrator` owns one active request, serializes commands/events, publishes `ChatViewState`, and coalesces streaming UI updates at `CHAT_UI_UPDATE_DELAY_MS` (50 ms).
- A current composer draft contains only normalized image metadata. It is limited to four images, moves to the user turn once, and is restored if local turn creation fails.
- Markdown, citations, clipboard, and external URLs use safe presentation adapters. Only normalized `http` and `https` links may reach `startAbility`.
- Onboarding and Settings keep replacement keys in page-local `@State`, preserve them across a temporary app background transition, clear them on page disappearance/process destruction, and expose only configured/not-configured state after persistence.

## Pre-Development Checklist

Before changing ArkUI or its page-facing application contracts:

1. Read [State Management](./state-management.md) and [Type Safety](./type-safety.md).
2. For chat, media, Markdown, sources, or sessions, also read [Component Guidelines](./component-guidelines.md).
3. For a new folder, page, or cross-layer projection, read [Directory Structure](./directory-structure.md).
4. For verification or visual changes, read [Quality Guidelines](./quality-guidelines.md).
5. Search existing typed projections and contract cases before creating a local helper or changing a constant.

All frontend code-spec documentation is English. UI copy may remain Simplified Chinese.
