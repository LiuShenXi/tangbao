import { AttachmentOrigin, NormalizedImage } from '../../../main/ets/domain/chat/ChatEntities';
import {
  MAX_NORMALIZED_IMAGE_BYTES,
  MediaFailure,
  OrientationTransform,
  PixelDimensions,
  exifOrientationTransform,
  remainingAttachmentSlots
} from '../../../main/ets/domain/media/MediaPolicies';
import { AttachmentDraftService } from '../../../main/ets/application/media/AttachmentDraftService';
import { MediaAcquisitionService } from '../../../main/ets/application/media/MediaAcquisitionService';
import { ImageNormalizer } from '../../../main/ets/infrastructure/media/ImageNormalizer';
import {
  DecodedImage,
  ImageCodecGateway,
  ImageNormalizerPort,
  MediaCacheGateway,
  MediaPickerOutcome,
  NormalizedImageFileGateway,
  StagedImage,
  SystemMediaPickerGateway
} from '../../../main/ets/infrastructure/media/MediaContracts';

class FakePicker implements SystemMediaPickerGateway {
  photoOutcome: MediaPickerOutcome = { kind: 'cancelled', staged: [] };
  cameraOutcome: MediaPickerOutcome = { kind: 'cancelled', staged: [] };
  readonly photoMaximums: Array<number> = [];
  cameraCalls = 0;

  async pickImages(maximumCount: number, _sessionId: string): Promise<MediaPickerOutcome> {
    this.photoMaximums.push(maximumCount);
    return this.photoOutcome;
  }

  async captureImage(_sessionId: string): Promise<MediaPickerOutcome> {
    this.cameraCalls += 1;
    return this.cameraOutcome;
  }
}

class FakeMediaFiles implements NormalizedImageFileGateway {
  readonly removed: Array<string> = [];
  readonly writes: Array<string> = [];

  async remove(relativePath: string): Promise<void> {
    this.removed.push(relativePath);
  }

  async writeNormalized(sessionId: string, attachmentId: string, extension: 'jpg' | 'png', _bytes: ArrayBuffer): Promise<string> {
    const path = 'attachments/' + sessionId + '/' + attachmentId + '.' + extension;
    this.writes.push(path);
    return path;
  }

  async writeThumbnail(sessionId: string, attachmentId: string, extension: 'jpg' | 'png', _bytes: ArrayBuffer): Promise<string> {
    const path = 'attachments/' + sessionId + '/' + attachmentId + '-thumb.' + extension;
    this.writes.push(path);
    return path;
  }
}

class FakeNormalizer implements ImageNormalizerPort {
  failAfter: number | undefined = undefined;
  calls = 0;

  async normalize(staged: StagedImage, sessionId: string): Promise<NormalizedImage> {
    this.calls += 1;
    if (this.failAfter !== undefined && this.calls > this.failAfter) {
      throw new MediaFailure('image_invalid');
    }
    return normalized(staged.id, staged.origin, sessionId);
  }
}

class FakeCodec implements ImageCodecGateway {
  readonly transforms: Array<string> = [];
  readonly scales: Array<string> = [];
  readonly encodes: Array<string> = [];
  readonly released: Array<DecodedImage> = [];
  private readonly dimensions: PixelDimensions;
  private readonly orientation: number | undefined;
  private readonly hasAlpha: boolean;
  private readonly encodedSizes: Array<number>;
  private failDecode = false;

  constructor(
    dimensions: PixelDimensions,
    orientation: number | undefined,
    hasAlpha: boolean,
    encodedSizes: Array<number>
  ) {
    this.dimensions = dimensions;
    this.orientation = orientation;
    this.hasAlpha = hasAlpha;
    this.encodedSizes = encodedSizes;
  }

  rejectDecode(): void {
    this.failDecode = true;
  }

  async decodeRgba(_sourcePath: string): Promise<DecodedImage> {
    if (this.failDecode) {
      throw new Error('fixture corrupt image');
    }
    const sourceDimensions: PixelDimensions = { width: this.dimensions.width, height: this.dimensions.height };
    const decoded: DecodedImage = {
      sourceDimensions: sourceDimensions,
      orientation: this.orientation,
      hasAlpha: this.hasAlpha
    };
    return decoded;
  }

  async transform(_image: DecodedImage, transform: OrientationTransform): Promise<void> {
    this.transforms.push(transform.rotateDegrees + ':' + transform.flipHorizontal + ':' + transform.flipVertical);
  }

  async scale(_image: DecodedImage, dimensions: PixelDimensions): Promise<void> {
    this.scales.push(dimensions.width + 'x' + dimensions.height);
  }

  async encode(_image: DecodedImage, mimeType: 'image/jpeg' | 'image/png', quality: number): Promise<ArrayBuffer> {
    this.encodes.push(mimeType + ':' + quality);
    const queuedSize = this.encodedSizes.shift();
    const size = queuedSize === undefined ? 32 : queuedSize;
    return new ArrayBuffer(size);
  }

  async release(image: DecodedImage): Promise<void> {
    this.released.push(image);
  }
}

export function verifyRemainingCapacityAndExifPolicies(): void {
  assertCondition(remainingAttachmentSlots(0) === 4 && remainingAttachmentSlots(3) === 1 && remainingAttachmentSlots(4) === 0,
    'Remaining capacity must be calculated from the fixed four-image limit.');
  expectMediaFailure((): void => {
    remainingAttachmentSlots(5);
  }, 'A fifth image must be rejected deterministically before any picker work.');
  const orientationFive = exifOrientationTransform(5);
  const orientationSeven = exifOrientationTransform(7);
  assertCondition(
    orientationFive.rotateDegrees === 90 && orientationFive.flipHorizontal && !orientationFive.flipVertical &&
    orientationSeven.rotateDegrees === 90 && !orientationSeven.flipHorizontal && orientationSeven.flipVertical,
    'EXIF transpose (5) and transverse (7) must retain their distinct transforms.'
  );
}

export async function verifyPickerCameraCancelAndLimitMapping(): Promise<void> {
  const picker = new FakePicker();
  const files = new FakeMediaFiles();
  const service = new MediaAcquisitionService(picker, new FakeNormalizer(), files);
  picker.photoOutcome = { kind: 'cancelled', staged: [staged('cancelled-photo', 'photo')] };
  const cancelled = await service.pickPhotos('session-a', 3);
  assertCondition(cancelled.kind === 'cancelled' && picker.photoMaximums[0] === 1,
    'PhotoViewPicker must receive remaining capacity and an empty/cancel result must stay non-error.');
  assertCondition(files.removed.indexOf('attachments/staging/cancelled-photo.tmp') >= 0,
    'Cancellation must clean any staging file before returning.');

  picker.cameraOutcome = { kind: 'selected', staged: [staged('camera-photo', 'camera')] };
  const captured = await service.capturePhoto('session-a', 3);
  assertCondition(captured.kind === 'added' && captured.attachments[0].origin === 'camera',
    'Camera success must map to a normalized camera attachment.');

  picker.cameraOutcome = { kind: 'failed', staged: [] };
  const failed = await service.capturePhoto('session-a', 3);
  assertCondition(failed.kind === 'failed', 'Camera failures must remain safe local failures.');

  const full = await service.pickPhotos('session-a', 4);
  assertCondition(full.kind === 'limitReached' && picker.photoMaximums.length === 1,
    'The fifth image must not invoke the system photo picker.');
}

export async function verifyStagingCleanupAfterPartialNormalisationFailure(): Promise<void> {
  const picker = new FakePicker();
  const normalizer = new FakeNormalizer();
  normalizer.failAfter = 1;
  const files = new FakeMediaFiles();
  picker.photoOutcome = { kind: 'selected', staged: [staged('one', 'photo'), staged('two', 'photo')] };
  const result = await new MediaAcquisitionService(picker, normalizer, files).pickPhotos('session-a', 0);
  assertCondition(result.kind === 'failed', 'Corrupt or unsupported input must fail locally.');
  assertCondition(
    files.removed.indexOf('attachments/session-a/one.jpg') >= 0 &&
    files.removed.indexOf('attachments/session-a/one-thumb.jpg') >= 0 &&
    files.removed.indexOf('attachments/staging/one.tmp') >= 0 &&
    files.removed.indexOf('attachments/staging/two.tmp') >= 0,
    'A partially prepared selection must clean normalized and staging files.'
  );
}

export async function verifyNormalizerAppliesExifBoundsRetriesAndThumbnailMetadata(): Promise<void> {
  const codec = new FakeCodec(
    dimensions(4000, 2000),
    5,
    false,
    [MAX_NORMALIZED_IMAGE_BYTES + 1, 1024, 128]
  );
  const files = new FakeMediaFiles();
  const image = await new ImageNormalizer(codec, files).normalize(staged('normal', 'photo'), 'session-a');
  assertCondition(
    image.mimeType === 'image/jpeg' && image.width === 1024 && image.height === 2048 && image.byteSize === 1024 &&
    image.thumbnailPath === 'attachments/session-a/normal-thumb.jpg',
    'Normalization must orient, bound, retry JPEG quality, and persist thumbnail metadata.'
  );
  assertCondition(
    codec.transforms[0] === '90:true:false' && codec.scales.indexOf('1024x2048') >= 0 && codec.scales.indexOf('144x288') >= 0,
    'EXIF 5 and aspect-preserving main/thumbnail dimensions must reach the codec.'
  );
  assertCondition(codec.encodes[0] === 'image/jpeg:82' && codec.encodes[1] === 'image/jpeg:72',
    'Opaque JPEG retries must start at quality 82 and lower quality before dimensions.');
  assertCondition(codec.released.length === 2 && files.removed.indexOf('attachments/staging/normal.tmp') >= 0,
    'Primary and thumbnail pixel resources plus staging must be released after success.');
}

export async function verifyNormalizerPreservesAlphaAndRejectsUnsafeInputs(): Promise<void> {
  const alphaCodec = new FakeCodec(dimensions(20, 10), 7, true, [64, 16]);
  const alpha = await new ImageNormalizer(alphaCodec, new FakeMediaFiles()).normalize(staged('alpha', 'photo'), 'session-a');
  assertCondition(
    alpha.mimeType === 'image/png' && alpha.normalizedPath.endsWith('.png') &&
    alphaCodec.encodes[0] === 'image/png:100' && alphaCodec.transforms[0] === '90:false:true',
    'Transparency must select PNG and still apply EXIF 7 transverse orientation.'
  );

  const corruptCodec = new FakeCodec(dimensions(1, 1), undefined, false, []);
  corruptCodec.rejectDecode();
  const corruptFiles = new FakeMediaFiles();
  try {
    await new ImageNormalizer(corruptCodec, corruptFiles).normalize(staged('corrupt', 'photo'), 'session-a');
  } catch (error) {
    assertCondition(error instanceof MediaFailure && error.code === 'image_invalid', 'Corrupt input must be reduced to image_invalid.');
    assertCondition(corruptFiles.removed.indexOf('attachments/staging/corrupt.tmp') >= 0, 'Corrupt staging must be deleted.');
    return;
  }
  throw new Error('Corrupt input must reject.');
}

export async function verifyNormalizerStopsAtTwoMiBCap(): Promise<void> {
  const sizes: Array<number> = [];
  for (let index = 0; index < 24; index += 1) {
    sizes.push(MAX_NORMALIZED_IMAGE_BYTES + 1);
  }
  const files = new FakeMediaFiles();
  try {
    await new ImageNormalizer(new FakeCodec(dimensions(2048, 2048), undefined, false, sizes), files)
      .normalize(staged('too-large', 'photo'), 'session-a');
  } catch (error) {
    assertCondition(error instanceof MediaFailure && error.code === 'image_invalid', 'Images that remain over 2 MiB must be rejected safely.');
    assertCondition(files.writes.length === 0 && files.removed.indexOf('attachments/staging/too-large.tmp') >= 0,
      'An over-cap image must not leave a final output file.');
    return;
  }
  throw new Error('The 2 MiB cap must be enforced.');
}

export async function verifyDraftStateRemovesAndFinalizesOnlyCurrentAttachments(): Promise<void> {
  const picker = new FakePicker();
  const files = new FakeMediaFiles();
  const acquisition = new MediaAcquisitionService(picker, new FakeNormalizer(), files);
  const drafts = new AttachmentDraftService(acquisition, files);
  await drafts.begin('session-a');
  picker.photoOutcome = { kind: 'selected', staged: [staged('draft-photo', 'photo')] };
  await drafts.addPhotos();
  assertCondition(drafts.list().length === 1, 'The draft owns only currently selected attachments.');
  assertCondition(await drafts.remove('draft-photo'), 'Removing a draft attachment must report success.');
  assertCondition(
    files.removed.indexOf('attachments/session-a/draft-photo.jpg') >= 0 &&
    files.removed.indexOf('attachments/session-a/draft-photo-thumb.jpg') >= 0,
    'Removing a draft attachment must delete full and thumbnail files.'
  );

  picker.cameraOutcome = { kind: 'selected', staged: [staged('draft-camera', 'camera')] };
  await drafts.addCameraPhoto();
  const finalized = drafts.finalize('message-a');
  assertCondition(
    finalized.sessionId === 'session-a' && finalized.attachments.length === 1 &&
    finalized.attachments[0].messageId === 'message-a' && finalized.attachments[0].origin === 'camera' && drafts.list().length === 0,
    'Finalization must associate one current-draft attachment with its message/session and clear draft-only state.'
  );
}

function staged(id: string, origin: AttachmentOrigin): StagedImage {
  return {
    id: id,
    origin: origin,
    relativePath: 'attachments/staging/' + id + '.tmp',
    absolutePath: '/sandbox/' + id + '.tmp',
    createdAt: 1
  };
}

function normalized(id: string, origin: AttachmentOrigin, sessionId: string): NormalizedImage {
  return {
    id: id,
    origin: origin,
    mimeType: 'image/jpeg',
    normalizedPath: 'attachments/' + sessionId + '/' + id + '.jpg',
    thumbnailPath: 'attachments/' + sessionId + '/' + id + '-thumb.jpg',
    width: 10,
    height: 8,
    byteSize: 100,
    createdAt: 1
  };
}

function dimensions(width: number, height: number): PixelDimensions {
  return { width: width, height: height };
}

function expectMediaFailure(operation: () => void, description: string): void {
  try {
    operation();
  } catch (error) {
    if (error instanceof MediaFailure) {
      return;
    }
  }
  throw new Error(description);
}

function assertCondition(condition: boolean, description: string): void {
  if (!condition) {
    throw new Error(description);
  }
}

export interface MediaContractCase {
  name: string;
  verify: () => void | Promise<void>;
}

export const MEDIA_CONTRACT_CASES: Array<MediaContractCase> = [
  { name: 'calculates remaining image slots and maps EXIF 5/7', verify: verifyRemainingCapacityAndExifPolicies },
  { name: 'maps picker/camera cancellation, success, failure, and fifth-image prevention', verify: verifyPickerCameraCancelAndLimitMapping },
  { name: 'cleans staged and partial files after normalization failure', verify: verifyStagingCleanupAfterPartialNormalisationFailure },
  { name: 'normalizes EXIF JPEGs with bounded retries and thumbnail metadata', verify: verifyNormalizerAppliesExifBoundsRetriesAndThumbnailMetadata },
  { name: 'preserves alpha as PNG and rejects corrupt local input', verify: verifyNormalizerPreservesAlphaAndRejectsUnsafeInputs },
  { name: 'enforces the per-image two MiB output cap', verify: verifyNormalizerStopsAtTwoMiBCap },
  { name: 'keeps attachment draft state local and finalizes associations', verify: verifyDraftStateRemovesAndFinalizesOnlyCurrentAttachments }
];
