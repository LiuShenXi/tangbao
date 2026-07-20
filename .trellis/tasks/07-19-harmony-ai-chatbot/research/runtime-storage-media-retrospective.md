## Bug Analysis: Device persistence and gallery runtime failures

### 1. Root Cause Category

- **Category**: D/E - Test Coverage Gap and Implicit Assumption
- **Specific Cause**: Pure contract tests covered bounded partial reads and writes, but did not prove that nova 14 accepts the chosen PhotoViewPicker URI opener. The device grants the URI successfully, yet its asynchronous `fileIo.open(uri)` path returns AccessCore `ENOENT`; `fileIo.openSync` can acquire the descriptor and the remaining byte transfer can still stay asynchronous and bounded. Separately, the RDB owner created a transaction while running statements through `RdbStore`, so the transaction connection blocked its own work.

### 2. Why Fixes Failed

1. Replacing one-shot copying with asynchronous chunks fixed the partial-I/O policy but retained the unsupported asynchronous URI opener.
2. Mock tests proved the copy loop, not the system grant-to-file-descriptor boundary.
3. One overwrite-install attempt completed after picker return and terminated the old process, producing an invalid `0/4` observation until the install race was identified.
4. Credential persistence was initially tied to persistent-after-uninstall metadata even though the local debug profile could not provision that permission; saving therefore failed before normal Asset Store lifetime could be tested.

### 3. Prevention Mechanisms

| Priority | Mechanism | Specific Action | Status |
| --- | --- | --- | --- |
| P0 | Device integration | Require nova 14 evidence for picker URI open, sandbox copy, preview, send, and completed assistant row | DONE |
| P0 | Architecture | Bind all transaction queries and writes to the same `relationalStore.Transaction` | DONE |
| P0 | Secure configuration | Use normal Asset Store lifetime; forbid unprovisioned persistent-after-uninstall metadata | DONE |
| P1 | Release process | Wait for overwrite install stabilization before interacting with the app and verify the new process is active | DONE |
| P1 | Documentation | Record descriptor-open compatibility separately from bounded asynchronous byte transfer | DONE |

### 4. Systematic Expansion

- **Similar Issues**: Camera output descriptors, attachment request encoding, and cleanup paths must each be exercised on device because Kit adapter behavior is not proven by pure policies.
- **Design Improvement**: Treat descriptor acquisition and byte-transfer policy as separate contracts; one can be synchronous without permitting synchronous bulk I/O.
- **Process Improvement**: A release claim requires UI evidence plus durable-row evidence. Build success or a picker result alone is insufficient.

### 5. Knowledge Capture

- [x] Updated media, database, and secure-configuration code-specs.
- [x] Updated the nova 14 physical-device checklist.
- [x] Added physical evidence: gallery draft `1/4`, normalized attachment metadata, completed image assistant row, force-stop/relaunch credential retention, and overwrite-install retention.
