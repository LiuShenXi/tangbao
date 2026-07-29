/** Stable limits shared by acquisition, normalisation, and draft state. */
export const MAX_DRAFT_ATTACHMENTS: number = 4;
export const NORMALIZED_MAX_EDGE: number = 2048;
export const THUMBNAIL_MAX_EDGE: number = 288;
/** Preserves photo detail while keeping each request image below the relay upload limit. */
export const MAX_NORMALIZED_IMAGE_BYTES: number = 2 * 1024 * 1024;
export const INITIAL_JPEG_QUALITY: number = 82;
export const MIN_JPEG_QUALITY: number = 52;
export const JPEG_QUALITY_STEP: number = 10;
export const MAX_DIMENSION_RETRIES: number = 4;

export type MediaFailureCode =
  | 'media_limit_reached'
  | 'media_cancelled'
  | 'image_invalid'
  | 'storage_failure'
  | 'media_unavailable';

/** Only a safe local category may leave the media boundary. */
export class MediaFailure extends Error {
  readonly code: MediaFailureCode;

  constructor(code: MediaFailureCode) {
    super(mediaFailureMessage(code));
    this.code = code;
  }
}

export interface PixelDimensions {
  width: number;
  height: number;
}

/** Operations are applied in the declared order: rotate, then horizontal/vertical flips. */
export interface OrientationTransform {
  rotateDegrees: number;
  flipHorizontal: boolean;
  flipVertical: boolean;
}

export interface CompressionAttempt {
  width: number;
  height: number;
  quality: number;
}

export function remainingAttachmentSlots(currentCount: number): number {
  if (!Number.isInteger(currentCount) || currentCount < 0 || currentCount > MAX_DRAFT_ATTACHMENTS) {
    throw new MediaFailure('media_limit_reached');
  }
  return MAX_DRAFT_ATTACHMENTS - currentCount;
}

export function exifOrientationTransform(orientation: number | undefined): OrientationTransform {
  switch (orientation === undefined ? 1 : orientation) {
    case 1:
      return { rotateDegrees: 0, flipHorizontal: false, flipVertical: false };
    case 2:
      return { rotateDegrees: 0, flipHorizontal: true, flipVertical: false };
    case 3:
      return { rotateDegrees: 180, flipHorizontal: false, flipVertical: false };
    case 4:
      return { rotateDegrees: 0, flipHorizontal: false, flipVertical: true };
    // EXIF transpose: rotate clockwise, then mirror on the displayed x-axis.
    case 5:
      return { rotateDegrees: 90, flipHorizontal: true, flipVertical: false };
    case 6:
      return { rotateDegrees: 90, flipHorizontal: false, flipVertical: false };
    // EXIF transverse: rotate clockwise, then mirror on the displayed y-axis.
    case 7:
      return { rotateDegrees: 90, flipHorizontal: false, flipVertical: true };
    case 8:
      return { rotateDegrees: 270, flipHorizontal: false, flipVertical: false };
    default:
      // Invalid EXIF is not trusted. Decode the pixels safely without a transform.
      return { rotateDegrees: 0, flipHorizontal: false, flipVertical: false };
  }
}

export function orientedDimensions(source: PixelDimensions, orientation: number | undefined): PixelDimensions {
  validateDimensions(source);
  const transform = exifOrientationTransform(orientation);
  if (transform.rotateDegrees === 90 || transform.rotateDegrees === 270) {
    return { width: source.height, height: source.width };
  }
  return { width: source.width, height: source.height };
}

export function constrainLongestEdge(source: PixelDimensions, maximumEdge: number): PixelDimensions {
  validateDimensions(source);
  if (!Number.isInteger(maximumEdge) || maximumEdge < 1) {
    throw new MediaFailure('image_invalid');
  }
  const longestEdge = Math.max(source.width, source.height);
  if (longestEdge <= maximumEdge) {
    return { width: source.width, height: source.height };
  }
  const scale = maximumEdge / longestEdge;
  return {
    width: Math.max(1, Math.floor(source.width * scale)),
    height: Math.max(1, Math.floor(source.height * scale))
  };
}

/** JPEG first lowers quality, then progressively reduces both dimensions. */
export function nextCompressionAttempt(
  current: CompressionAttempt,
  preserveTransparency: boolean
): CompressionAttempt | undefined {
  const currentDimensions: PixelDimensions = { width: current.width, height: current.height };
  validateDimensions(currentDimensions);
  if (!preserveTransparency && current.quality > MIN_JPEG_QUALITY) {
    return {
      width: current.width,
      height: current.height,
      quality: Math.max(MIN_JPEG_QUALITY, current.quality - JPEG_QUALITY_STEP)
    };
  }
  if (current.width <= 1 || current.height <= 1) {
    return undefined;
  }
  return {
    width: Math.max(1, Math.floor(current.width * 0.8)),
    height: Math.max(1, Math.floor(current.height * 0.8)),
    quality: INITIAL_JPEG_QUALITY
  };
}

export function mediaFailureMessage(code: MediaFailureCode): string {
  switch (code) {
    case 'media_limit_reached':
      return 'Only four images can be attached to one message.';
    case 'media_cancelled':
      return 'Image selection was cancelled.';
    case 'storage_failure':
      return 'The image could not be saved locally.';
    case 'media_unavailable':
      return 'The system image picker is currently unavailable.';
    default:
      return 'This image could not be prepared safely.';
  }
}

function validateDimensions(value: PixelDimensions): void {
  if (
    !Number.isInteger(value.width) || !Number.isInteger(value.height) ||
    value.width < 1 || value.height < 1 || value.width > 65535 || value.height > 65535
  ) {
    throw new MediaFailure('image_invalid');
  }
}
