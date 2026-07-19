import { image } from '@kit.ImageKit';
import { MediaFailure, OrientationTransform, PixelDimensions } from '../../domain/media/MediaPolicies';
import { DecodedImage, ImageCodecGateway } from './MediaContracts';

/**
 * Narrow API-24 Image Kit adapter. ImageSource, PixelMap, and ImagePacker are
 * each released in finally paths; callers cannot retain any native handle.
 */
export class HarmonyImageCodec implements ImageCodecGateway {
  /** Native handles stay private to this adapter instead of widening DecodedImage. */
  private readonly pixelMaps: Map<DecodedImage, image.PixelMap> = new Map<DecodedImage, image.PixelMap>();

  async decodeRgba(sourcePath: string): Promise<DecodedImage> {
    const source = image.createImageSource(sourcePath);
    if (source === undefined) {
      throw new MediaFailure('image_invalid');
    }
    try {
      const sourceInfo = await source.getImageInfo();
      const orientationValue = await source.getImageProperty(image.PropertyKey.ORIENTATION);
      const pixelMap = await source.createPixelMap({
        editable: true,
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      const pixelInfo = await pixelMap.getImageInfo();
      const decoded: DecodedImage = {
        sourceDimensions: { width: sourceInfo.size.width, height: sourceInfo.size.height },
        orientation: parseOrientation(orientationValue),
        hasAlpha: pixelInfo.alphaType !== image.AlphaType.OPAQUE
      };
      this.pixelMaps.set(decoded, pixelMap);
      return decoded;
    } finally {
      try {
        await source.release();
      } catch (_) {}
    }
  }

  async transform(decoded: DecodedImage, transform: OrientationTransform): Promise<void> {
    const pixelMap = this.requirePixelMap(decoded);
    if (transform.rotateDegrees !== 0) {
      await pixelMap.rotate(transform.rotateDegrees);
    }
    if (transform.flipHorizontal || transform.flipVertical) {
      await pixelMap.flip(transform.flipHorizontal, transform.flipVertical);
    }
  }

  async scale(decoded: DecodedImage, dimensions: PixelDimensions): Promise<void> {
    const pixelMap = this.requirePixelMap(decoded);
    const current = await pixelMap.getImageInfo();
    if (current.size.width !== dimensions.width || current.size.height !== dimensions.height) {
      await pixelMap.scale(dimensions.width / current.size.width, dimensions.height / current.size.height);
    }
  }

  async encode(decoded: DecodedImage, mimeType: 'image/jpeg' | 'image/png', quality: number): Promise<ArrayBuffer> {
    const pixelMap = this.requirePixelMap(decoded);
    const packer = image.createImagePacker();
    try {
      return await packer.packing(pixelMap, { format: mimeType, quality: quality });
    } finally {
      try {
        await packer.release();
      } catch (_) {}
    }
  }

  async release(decoded: DecodedImage): Promise<void> {
    const pixelMap = this.requirePixelMap(decoded);
    this.pixelMaps.delete(decoded);
    await pixelMap.release();
  }

  private requirePixelMap(decoded: DecodedImage): image.PixelMap {
    const pixelMap = this.pixelMaps.get(decoded);
    if (pixelMap === undefined) {
      throw new MediaFailure('image_invalid');
    }
    return pixelMap;
  }
}

function parseOrientation(value: string): number | undefined {
  const parsed = Number.parseInt(value, 10);
  return parsed >= 1 && parsed <= 8 ? parsed : undefined;
}
