import { NormalizedImage } from '../../domain/chat/ChatEntities';
import {
  CompressionAttempt,
  constrainLongestEdge,
  exifOrientationTransform,
  INITIAL_JPEG_QUALITY,
  MAX_DIMENSION_RETRIES,
  MAX_NORMALIZED_IMAGE_BYTES,
  NORMALIZED_MAX_EDGE,
  orientedDimensions,
  PixelDimensions,
  THUMBNAIL_MAX_EDGE,
  nextCompressionAttempt,
  MediaFailure
} from '../../domain/media/MediaPolicies';
import {
  DecodedImage,
  ImageCodecGateway,
  ImageNormalizerPort,
  NormalizedImageFileGateway,
  StagedImage
} from './MediaContracts';

/**
 * Converts one sandbox-staged image into bounded, display-safe files. The
 * platform codec owns native resources; this class owns retry and cleanup
 * policy. Picker URIs and original names never cross this boundary.
 */
export class ImageNormalizer implements ImageNormalizerPort {
  private readonly codec: ImageCodecGateway;
  private readonly files: NormalizedImageFileGateway;

  constructor(codec: ImageCodecGateway, files: NormalizedImageFileGateway) {
    this.codec = codec;
    this.files = files;
  }

  async normalize(staged: StagedImage, sessionId: string): Promise<NormalizedImage> {
    let normalizedPath: string | undefined = undefined;
    let thumbnailPath: string | undefined = undefined;
    try {
      const primary = await this.codec.decodeRgba(staged.absolutePath);
      try {
        const displayDimensions = orientedDimensions(primary.sourceDimensions, primary.orientation);
        const targetDimensions = constrainLongestEdge(displayDimensions, NORMALIZED_MAX_EDGE);
        const transform = exifOrientationTransform(primary.orientation);
        await this.codec.transform(primary, transform);
        await this.codec.scale(primary, targetDimensions);

        const mimeType: 'image/jpeg' | 'image/png' = primary.hasAlpha ? 'image/png' : 'image/jpeg';
        const extension: 'jpg' | 'png' = primary.hasAlpha ? 'png' : 'jpg';
        const encoded = await this.encodeWithinLimit(primary, targetDimensions, mimeType, primary.hasAlpha);
        normalizedPath = await this.files.writeNormalized(sessionId, staged.id, extension, encoded.bytes);

        const thumbnail = await this.codec.decodeRgba(staged.absolutePath);
        try {
          const thumbnailDimensions = constrainLongestEdge(
            orientedDimensions(thumbnail.sourceDimensions, thumbnail.orientation),
            THUMBNAIL_MAX_EDGE
          );
          await this.codec.transform(thumbnail, exifOrientationTransform(thumbnail.orientation));
          await this.codec.scale(thumbnail, thumbnailDimensions);
          const thumbnailBytes = await this.codec.encode(thumbnail, mimeType, primary.hasAlpha ? 100 : INITIAL_JPEG_QUALITY);
          thumbnailPath = await this.files.writeThumbnail(sessionId, staged.id, extension, thumbnailBytes);
        } finally {
          await releaseQuietly(this.codec, thumbnail);
        }

        return {
          id: staged.id,
          origin: staged.origin,
          mimeType: mimeType,
          normalizedPath: normalizedPath,
          thumbnailPath: thumbnailPath,
          width: encoded.width,
          height: encoded.height,
          byteSize: encoded.bytes.byteLength,
          createdAt: staged.createdAt
        };
      } finally {
        await releaseQuietly(this.codec, primary);
      }
    } catch (error) {
      await removeQuietly(this.files, thumbnailPath);
      await removeQuietly(this.files, normalizedPath);
      if (error instanceof MediaFailure) {
        throw error;
      }
      throw new MediaFailure('image_invalid');
    } finally {
      // A staged picker/camera file is never a retained attachment.
      await removeQuietly(this.files, staged.relativePath);
    }
  }

  private async encodeWithinLimit(
    image: DecodedImage,
    initialDimensions: PixelDimensions,
    mimeType: 'image/jpeg' | 'image/png',
    preserveTransparency: boolean
  ): Promise<EncodedImage> {
    let attempt: CompressionAttempt = {
      width: initialDimensions.width,
      height: initialDimensions.height,
      quality: INITIAL_JPEG_QUALITY
    };
    let dimensionRetries = 0;
    while (true) {
      const bytes = await this.codec.encode(image, mimeType, preserveTransparency ? 100 : attempt.quality);
      if (bytes.byteLength <= MAX_NORMALIZED_IMAGE_BYTES) {
        return { bytes: bytes, width: attempt.width, height: attempt.height };
      }
      const next = nextCompressionAttempt(attempt, preserveTransparency);
      if (next === undefined) {
        throw new MediaFailure('image_invalid');
      }
      if (next.width !== attempt.width || next.height !== attempt.height) {
        dimensionRetries += 1;
        if (dimensionRetries > MAX_DIMENSION_RETRIES) {
          throw new MediaFailure('image_invalid');
        }
        const reducedDimensions: PixelDimensions = { width: next.width, height: next.height };
        await this.codec.scale(image, reducedDimensions);
      }
      attempt = next;
    }
  }
}

interface EncodedImage {
  bytes: ArrayBuffer;
  width: number;
  height: number;
}

async function releaseQuietly(codec: ImageCodecGateway, image: DecodedImage): Promise<void> {
  try {
    await codec.release(image);
  } catch (_) {}
}

async function removeQuietly(files: NormalizedImageFileGateway, path: string | undefined): Promise<void> {
  if (path === undefined) {
    return;
  }
  try {
    await files.remove(path);
  } catch (_) {}
}
