# Hook Guidelines - N/A for Tangbao

Tangbao does not use React, React hooks, React Query, SWR, or custom `use*` hooks. This guide is intentionally **N/A**, not an unfinished template.

Use ArkUI declarations instead:

- `@State` for visual-local mutable state such as a text draft, sheet visibility, or Settings replacement-key draft.
- `@Prop` for immutable parent input and `@Link` only where the child must mutate a parent-owned visual value.
- `aboutToAppear` / `aboutToDisappear` to subscribe/unsubscribe and clear sensitive local drafts.
- an injected typed application service for commands and asynchronous work; do not start fetches or open secure storage directly from a component lifecycle callback.

If a reusable lifecycle helper is proposed, first determine whether it belongs as an ArkUI component method, an application service, or a typed projection. Do not introduce a React-style hook abstraction solely by name.
