import { NormalizedImage } from '../../domain/chat/ChatEntities';
import { MediaFailure, remainingAttachmentSlots } from '../../domain/media/MediaPolicies';
import {
  ImageNormalizerPort,
  MediaCacheGateway,
  MediaPickerOutcome,
  StagedImage,
  SystemMediaPickerGateway
} from '../../infrastructure/media/MediaContracts';

export type MediaAcquisitionKind = 'added' | 'cancelled' | 'failed' | 'limitReached';

/** A UI-safe result; native picker and decoder errors never leak from this service. */
export interface MediaAcquisitionResult {
  kind: MediaAcquisitionKind;
  attachments: Array<NormalizedImage>;
}

/**
 * Coordinates system acquisition with normalisation. It accepts only a current
 * count, so the fifth attachment is rejected before a picker/camera can open.
 */
export class MediaAcquisitionService {
  private readonly picker: SystemMediaPickerGateway;
  private readonly normalizer: ImageNormalizerPort;
  private readonly files: MediaCacheGateway;

  constructor(picker: SystemMediaPickerGateway, normalizer: ImageNormalizerPort, files: MediaCacheGateway) {
    this.picker = picker;
    this.normalizer = normalizer;
    this.files = files;
  }

  async pickPhotos(sessionId: string, currentCount: number): Promise<MediaAcquisitionResult> {
    let remaining: number;
    try {
      remaining = remainingAttachmentSlots(currentCount);
    } catch (_) {
      return { kind: 'limitReached', attachments: [] };
    }
    if (remaining === 0) {
      return { kind: 'limitReached', attachments: [] };
    }
    return this.normalizePickerOutcome(await this.picker.pickImages(remaining, sessionId), sessionId);
  }

  async capturePhoto(sessionId: string, currentCount: number): Promise<MediaAcquisitionResult> {
    try {
      if (remainingAttachmentSlots(currentCount) === 0) {
        return { kind: 'limitReached', attachments: [] };
      }
    } catch (_) {
      return { kind: 'limitReached', attachments: [] };
    }
    return this.normalizePickerOutcome(await this.picker.captureImage(sessionId), sessionId);
  }

  private async normalizePickerOutcome(outcome: MediaPickerOutcome, sessionId: string): Promise<MediaAcquisitionResult> {
    if (outcome.kind === 'cancelled') {
      await removeStaged(this.files, outcome.staged);
      return { kind: 'cancelled', attachments: [] };
    }
    if (outcome.kind !== 'selected' || outcome.staged.length === 0) {
      await removeStaged(this.files, outcome.staged);
      return { kind: 'failed', attachments: [] };
    }
    const attachments: Array<NormalizedImage> = [];
    try {
      for (let index = 0; index < outcome.staged.length; index += 1) {
        attachments.push(await this.normalizer.normalize(outcome.staged[index], sessionId));
      }
      return { kind: 'added', attachments: attachments };
    } catch (error) {
      await removeAttachments(this.files, attachments);
      await removeStaged(this.files, outcome.staged);
      // Corrupt/unsupported images and storage failures are intentionally one
      // local failure outcome, never a picker URI or native exception string.
      if (error instanceof MediaFailure) {
        return { kind: 'failed', attachments: [] };
      }
      return { kind: 'failed', attachments: [] };
    }
  }
}

async function removeStaged(files: MediaCacheGateway, staged: Array<StagedImage>): Promise<void> {
  for (let index = 0; index < staged.length; index += 1) {
    try {
      await files.remove(staged[index].relativePath);
    } catch (_) {}
  }
}

async function removeAttachments(files: MediaCacheGateway, attachments: Array<NormalizedImage>): Promise<void> {
  for (let index = 0; index < attachments.length; index += 1) {
    try {
      await files.remove(attachments[index].normalizedPath);
    } catch (_) {}
    if (attachments[index].thumbnailPath !== undefined) {
      try {
        await files.remove(attachments[index].thumbnailPath!);
      } catch (_) {}
    }
  }
}
