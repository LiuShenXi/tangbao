# Tangbao Backend and Infrastructure Code-Specs

> Executable contracts for the local client backend: domain ports, HarmonyOS adapters, persistence, streaming, credentials, media, and verification.

## Status

All entries below are project-specific, code-grounded specifications for the implemented Tangbao baseline (RDB schema v3 and Responses-only streaming).

| Spec | Description | Status |
| --- | --- | --- |
| [Backend and Infrastructure Layout](./directory-structure.md) | Layer ownership, dependency direction, and test placement | Active |
| [Responses Streaming and Search Compatibility](./responses-streaming.md) | Responses DTO/SSE, completion semantics, and strict one-time search fallback | Active |
| [RDB Persistence and Attachment Cleanup](./database-guidelines.md) | Schema v3, migrations, transactions, checkpoints, and durable cleanup | Active |
| [Secure Credentials and Non-secret Settings](./secure-configuration.md) | Fixed Asset Store aliases and Preferences allowlist | Active |
| [Media Normalization and Data URL Lifecycle](./media-lifecycle.md) | Staging, bounded normalization, request-only Base64, and cache ownership | Active |
| [Safe Error Boundaries](./error-handling.md) | `AppError` taxonomy and platform/provider exception sanitization | Active |
| [Diagnostics and Logging Exclusion Zones](./logging-guidelines.md) | Safe diagnostic fields and forbidden secret/content output | Active |
| [Backend Quality, Builds, and Release Security](./quality-guidelines.md) | Contract tests, clean builds, and sanitized release security scan | Active |

Every cross-layer or infrastructure change must update the relevant spec and retain its seven sections: Scope / Trigger, Signatures, Contracts, Validation & Error Matrix, Good / Base / Bad Cases, Tests Required, and Wrong vs Correct.

**Language:** English.
