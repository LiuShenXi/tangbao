# Media Normalization and Data URL Lifecycle

> Executable lifecycle for gallery/camera images from sandbox staging to request-only Data URLs and durable cleanup.

## 1. Scope / Trigger

- **Trigger:** changing image acquisition, normalization limits, attachment metadata, cache-file behavior, or Responses image encoding.
- **Scope:** `domain/media/MediaPolicies.ets`, `infrastructure/media/`, `infrastructure/persistence/AttachmentFileStore.ets`, `application/media/AttachmentDraftService.ets`, and `AttachmentDataUrlEncoder.ets`.
- Images are local attachment files plus metadata, never provider payloads. The media boundary exists so picker URIs, original filenames, decoded pixel resources, and Base64 cannot leak into chat records or logs.

## 2. Signatures

```ts
interface ImageNormalizerPort {
  normalize(staged: StagedImage, sessionId: string): Promise<NormalizedImage>;
}

interface AttachmentRequestImagePort {
  encode(attachments: Array<Attachment>): Promise<Array<RequestImageData>>;
}

interface Attachment {
  id: string; messageId: string; origin: 'photo' | 'camera';
  mimeType: string; normalizedPath: string; thumbnailPath?: string;
  width: number; height: number; byteSize: number; createdAt: number;
}
```

`ImageNormalizer.normalize()` consumes a `StagedImage` under `attachments/staging`; `AttachmentDataUrlEncoder.encode()` reads only an already-normalized attachment immediately before a single network request.

## 3. Contracts

- Maximum draft/request attachments is four. `NORMALIZED_MAX_EDGE` is 2048, `THUMBNAIL_MAX_EDGE` is 288, and `MAX_NORMALIZED_IMAGE_BYTES` is 2 MiB.
- `AttachmentFileStore` immediately copies a gallery URI into app-owned staging or creates an app-owned camera destination. System URIs, original names, and external locations must not cross `MediaStagingGateway`.
- `ImageNormalizer` decodes staged files as RGBA, applies EXIF orientation, bounds the longest edge, writes JPEG for opaque pixels or PNG for alpha, writes a thumbnail, and releases Image Kit resources. JPEG lowers quality then dimensions; failures remove partial output and always remove the staged source.
- Every retained path is a relative `attachments/<sessionId>/<filename>` path accepted by `validateAttachmentRelativePath()`. Attachment metadata is the sole durable representation.
- `AttachmentDraftService` owns unsent `NormalizedImage`s. `finalize(messageId)` transfers them once into `Attachment` records; `restore()` is permitted only when a local turn transaction failed. Removing/discarding a draft removes both normalized and thumbnail files.
- The Data URL encoder validates MIME, metadata byte size, path, and actual file size before converting to Base64. It returns the string only to `ChatOrchestrator`/`ResponsesRequestBuilder`; no Data URL may be written, retained after `encode()` settles, logged, or included in an error.

## 4. Validation & Error Matrix

| Condition | Result | Required behavior |
| --- | --- | --- |
| Fifth selection or capture | `MediaFailure('media_limit_reached')` | Do not invoke/accept another picker result. |
| User cancels picker/camera | `MediaFailure('media_cancelled')` or a cancelled acquisition result | Keep existing draft untouched. |
| Corrupt/oversized/unsafe decode, invalid dimensions, compression exhaustion | `MediaFailure('image_invalid')` | Delete staged and partial files; show safe local copy. |
| Staging/camera/file write failure | mapped safe media/storage failure | Do not retain an external URI or partial attachment. |
| Invalid persisted path, wrong MIME, metadata/file-size mismatch, >2 MiB | encoder rejects before request | Do not create Data URL or start network. |
| Draft transaction fails after `finalize` | `AttachmentDraftService.restore()` | Return ownership to the current draft without copying files. |
| Session deletion cleanup fails | durable `attachment_cleanup` retry | Do not restore deleted records merely because a file remains. |

## 5. Good / Base / Bad Cases

- **Good:** a rotated opaque gallery JPEG is staged, EXIF-corrected, resized to no more than 2048 px, compressed to no more than 2 MiB, stored with a 288 px thumbnail, then encoded as one request-only `data:image/jpeg;base64,...` value.
- **Base:** an image with alpha remains a bounded PNG; a text-only send calls the encoder with an empty array and has no media state.
- **Bad:** persist `dataUrl` on `Attachment` or in RDB so it can be reused for regenerate. This multiplies sensitive payload lifetime and database size.
- **Bad:** pass `file://`, picker URI, `C:\...`, `../...`, or a path containing backslashes to a file adapter.
- **Bad:** return after primary-file write fails without removing a thumbnail/staging file or releasing the codec resource.

## 6. Tests Required

Update `entry/src/ohosTest/ets/test/MediaContractCases.ets` for media behavior. Assertions must cover:

- remaining capacity, gallery/camera cancellation, system picker failure mapping, and fifth-image prevention;
- EXIF 5/7 transformations, edge limits, JPEG quality/dimension retries, alpha-preserving PNG, dimensions/byte-size metadata, and 2 MiB cap;
- staged/primary/thumbnail cleanup on partial normalization failure and codec resource release;
- draft remove/discard/finalize/restore behavior; and
- Data URL creation only for valid normalized files, with invalid paths/MIME/length rejected before network usage.

Also retain persistence cleanup coverage in `PersistenceContractCases.ets` and device media smoke as applicable. Run `.\scripts\build.ps1 -Task domainTests` and a clean app build for Kit adapter changes.

## 7. Wrong vs Correct

### Wrong

```ts
attachment.dataUrl = await base64(pickerUri);
await repository.saveAttachments([attachment]);
logger.debug('image=' + attachment.dataUrl);
```

### Correct

```ts
const normalized = await normalizer.normalize(staged, sessionId);
const attachment = draft.finalize(messageId).attachments[0]; // metadata and relative paths only
const images = await dataUrlEncoder.encode([attachment]); // immediately before one request
await network.stream({ ...request, currentImages: images }, observer);
```
