# Phase F Streaming Core Verification

## Implemented scope

- Typed `/responses` request construction for the selected Sol or Terra model,
  supported reasoning effort, latest 12 complete text-only turns, optional
  current-message image Data URLs, `store: false`, streaming, and the native
  web-search declaration.
- UTF-8-safe NetworkKit stream framing for LF/CRLF, comments, split lines,
  multiple events, final unterminated data, and optional `[DONE]`.
- Typed Responses event decoding with reasoning-content discard, authoritative
  `response.completed`, safe error mapping, normalized web sources, and safe
  URL citations.
- A NetworkKit adapter that validates HTTPS through the system trust store,
  disables cache, uses finite timeouts, registers listeners before request
  start, bounds pre-status bytes, ignores data callbacks after `dataEnd` even
  while status is settling, and destroys a request exactly once.

## Official Responses API design influence

- Streaming is treated as typed SSE events, rather than assuming byte chunks
  correspond to JSON records or text deltas.
- `response.completed` is the authoritative completion signal. `[DONE]` is
  accepted for compatibility but never substitutes for a completed response.
- Request input uses `input_text` and current-message `input_image` Data URL
  parts with `detail: "auto"`; image file normalization/encoding remains a
  later media-layer responsibility.
- `store: false` is set on every request so the client does not request server
  retention of conversation data.
- Native web search is declared with `tool_choice: "auto"` and
  `web_search_call.action.sources`; both tool sources and `url_citation`
  annotations are normalized to visible, clickable `http`/`https` records.

## Verification

- Shared local manifest: 33 passing cases, including 6 streaming cases.
- `entry@ohosTest` compiled and packaged successfully.
- Clean production app build completed successfully.
- The API 24 emulator at `127.0.0.1:5555` installed and launched
  `com.monas.tangbao` successfully. No external Responses request was made.

## Limitations intentionally retained for later phases

- Phase F1/F2 exposes the transport and typed events only; Phase F3 will own
  chat-record creation, reducer dispatch, checkpointing, persistence, retry,
  and regenerate orchestration.
- Image Data URL generation is deferred until the image normalizer exists.
- Search-tool rejection fallback is a Phase I capability policy; this phase
  maps the error safely and does not issue an automatic second request.
- The current compatible endpoint does not support reliable retrieve/resume,
  so early stream close is represented as interrupted rather than resumed.
