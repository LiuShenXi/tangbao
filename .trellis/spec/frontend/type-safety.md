# ArkTS Type Safety and SDK Interop

## Scenario: Typed ArkUI Inputs and Narrow Platform Boundaries

### 1. Scope / Trigger

Apply this to every ArkUI page/component change, new application projection, and HarmonyOS Kit call. ArkTS rejects structural typing in several Kit boundaries; the fix is an explicit declared boundary, not a broad cast or `any`.

### 2. Signatures

```ts
export interface AttachmentPreviewItem {
  id: string;
  thumbnailUri: string;
  description: string;
}

export interface SearchSourceDisplayItem {
  id: string;
  title: string;
  domain: string;
  url: string;
  citationStart?: number;
  citationEnd?: number;
}

export class ChatPlatformAdapter {
  constructor(context: common.UIAbilityContext, toast: ChatToast) {}
  copy(text: string): void {}
  openLink(rawUrl: string): void {}
}
```

Use explicit `interface`, `type`, and `class` declarations for public contracts. `@Prop` and `@BuilderParam` should name their entity/callback types rather than infer an unbounded object shape.

### 3. Contracts

- `unknown` provider payloads are decoded once in infrastructure; UI receives `ResponseStreamEvent`, `ChatMessage`, and `SearchSource`, never provider JSON.
- Native `PixelMap`, picker URI, Data URL, `ResultSet`, Asset Store attributes, and API keys never cross into an ArkUI prop/state field.
- The permitted page interop casts are narrow and documented: host context to `common.UIAbilityContext` for `startAbility`, and host context to `common.Context` for sandbox file URI construction. Catch failure and return no platform adapter/empty thumbnail URI.
- Do not introduce structural stand-ins for `BusinessError`; the platform code field boundary is handled in the adapter that owns it.
- Copy arrays when exposing mutable application data (`slice()`); do not give a page ownership of an orchestrator collection.

### 4. Validation & Error Matrix

| Input/boundary | Validation owner | Required outcome |
| --- | --- | --- |
| raw Responses/SSE JSON | event decoder | closed typed event or ignored unknown type |
| source URL | source policy and `safeLinkForOpen` | normalized HTTP(S), otherwise not opened |
| native host context | `ChatPage.platform` / `thumbnailUri` | narrow cast in `try`; degrade safely on failure |
| credential replacement | configuration service | request-local override only; never return in snapshot |
| picker result | media services | normalized metadata or `cancelled`/`failed`/`limitReached` |

### 5. Good / Base / Bad

- Good: `searchSourceDisplayItems(sources)` normalizes and deduplicates before `SearchSources` renders it.
- Base: a private builder callback may be typed `(_: string) => void` when it intentionally ignores its input.
- Bad: `(value as any).url`, a page-specific `{ url?: string }` cast, or an `as common.UIAbilityContext` cast outside the immediate Kit call boundary.

### 6. Tests Required

- Add decoder/policy cases for a new external shape before the UI consumes it.
- Add UI contract cases for unsafe URL rejection, source deduplication, and stable typed row identity where applicable.
- Build the production module and `entry@ohosTest`; SDK declaration changes require the API-23-compatible compile path.

### 7. Wrong vs Correct

```ts
// Wrong: raw UI input bypasses the URL policy.
this.context.startAbility({ action: 'ohos.want.action.viewData', uri: rawUrl });

// Correct: the adapter accepts only the typed, validated result.
const url = safeLinkForOpen(rawUrl);
if (url !== undefined) this.context.startAbility({ action: 'ohos.want.action.viewData', uri: url });
```
