import { NormalizedImage, AttachmentOrigin } from '../../domain/chat/ChatEntities';
import { OrientationTransform, PixelDimensions } from '../../domain/media/MediaPolicies';

/** A temporary file inside filesDir/attachments/staging. Never contains a picker URI. */
export interface StagedImage {
  id: string;
  origin: AttachmentOrigin;
  relativePath: string;
  absolutePath: string;
  createdAt: number;
}

export type MediaPickerOutcomeKind = 'selected' | 'cancelled' | 'failed';

/** Native error details are intentionally discarded at the platform boundary. */
export interface MediaPickerOutcome {
  kind: MediaPickerOutcomeKind;
  staged: Array<StagedImage>;
}

/** System adapters return only sandbox-staged files, never externally-owned URIs. */
export interface SystemMediaPickerGateway {
  pickImages(maximumCount: number, sessionId: string): Promise<MediaPickerOutcome>;
  captureImage(sessionId: string): Promise<MediaPickerOutcome>;
}

export interface MediaCacheGateway {
  remove(relativePath: string): Promise<void>;
}

/** Creates only controlled staging paths and copies temporary picker access immediately. */
export interface MediaStagingGateway extends MediaCacheGateway {
  copyPickerUri(uri: string, sessionId: string, attachmentId: string): Promise<StagedImage>;
  createCameraStaging(sessionId: string, attachmentId: string): Promise<StagedImage>;
  toFileUri(absolutePath: string): string;
}

/** Source information after decoding. Pixel data is always requested as RGBA. */
export interface DecodedImage {
  sourceDimensions: PixelDimensions;
  orientation: number | undefined;
  hasAlpha: boolean;
}

/** Image Kit is isolated so policy/orchestration can be tested without a device photo. */
export interface ImageCodecGateway {
  decodeRgba(sourcePath: string): Promise<DecodedImage>;
  transform(image: DecodedImage, transform: OrientationTransform): Promise<void>;
  scale(image: DecodedImage, dimensions: PixelDimensions): Promise<void>;
  encode(image: DecodedImage, mimeType: 'image/jpeg' | 'image/png', quality: number): Promise<ArrayBuffer>;
  release(image: DecodedImage): Promise<void>;
}

export interface NormalizedImageFileGateway extends MediaCacheGateway {
  writeNormalized(sessionId: string, attachmentId: string, extension: 'jpg' | 'png', bytes: ArrayBuffer): Promise<string>;
  writeThumbnail(sessionId: string, attachmentId: string, extension: 'jpg' | 'png', bytes: ArrayBuffer): Promise<string>;
}

export interface ImageNormalizerPort {
  normalize(staged: StagedImage, sessionId: string): Promise<NormalizedImage>;
}
