import { Attachment, NormalizedImage } from '../../domain/chat/ChatEntities';
import { MAX_DRAFT_ATTACHMENTS, MediaFailure } from '../../domain/media/MediaPolicies';
import { MediaCacheGateway } from '../../infrastructure/media/MediaContracts';
import { MediaAcquisitionResult, MediaAcquisitionService } from './MediaAcquisitionService';

export interface FinalizedAttachmentDraft {
  sessionId: string;
  attachments: Array<Attachment>;
}

/** Narrow composer boundary consumed by the chat orchestrator, never by a page. */
export interface ComposerAttachmentDraftPort {
  begin(sessionId: string): Promise<void>;
  list(): Array<NormalizedImage>;
  addPhotos(): Promise<MediaAcquisitionResult>;
  addCameraPhoto(): Promise<MediaAcquisitionResult>;
  remove(attachmentId: string): Promise<boolean>;
  discard(): Promise<void>;
  finalize(messageId: string): FinalizedAttachmentDraft;
  restore(finalized: FinalizedAttachmentDraft): Promise<void>;
}

/**
 * Holds attachments for one unsent composer draft only. It has no repository
 * dependency and therefore cannot persist a picker URI/base64 or accidentally
 * attach a later image to message history.
 */
export class AttachmentDraftService implements ComposerAttachmentDraftPort {
  private readonly acquisition: MediaAcquisitionService;
  private readonly files: MediaCacheGateway;
  private sessionId: string | undefined = undefined;
  private attachments: Array<NormalizedImage> = [];

  constructor(acquisition: MediaAcquisitionService, files: MediaCacheGateway) {
    this.acquisition = acquisition;
    this.files = files;
  }

  async begin(sessionId: string): Promise<void> {
    if (sessionId.trim().length === 0) {
      throw new MediaFailure('image_invalid');
    }
    if (this.sessionId !== undefined && this.sessionId !== sessionId) {
      await this.discard();
    }
    this.sessionId = sessionId;
  }

  list(): Array<NormalizedImage> {
    return this.attachments.slice();
  }

  async addPhotos(): Promise<MediaAcquisitionResult> {
    return await this.add(await this.acquisition.pickPhotos(this.requireSession(), this.attachments.length));
  }

  async addCameraPhoto(): Promise<MediaAcquisitionResult> {
    return await this.add(await this.acquisition.capturePhoto(this.requireSession(), this.attachments.length));
  }

  async remove(attachmentId: string): Promise<boolean> {
    for (let index = 0; index < this.attachments.length; index += 1) {
      const attachment = this.attachments[index];
      if (attachment.id === attachmentId) {
        this.attachments.splice(index, 1);
        await removeAttachmentFiles(this.files, attachment);
        return true;
      }
    }
    return false;
  }

  async discard(): Promise<void> {
    const current = this.attachments;
    this.attachments = [];
    this.sessionId = undefined;
    for (let index = 0; index < current.length; index += 1) {
      await removeAttachmentFiles(this.files, current[index]);
    }
  }

  /** Transfers ownership to the future user-message transaction without copying a file. */
  finalize(messageId: string): FinalizedAttachmentDraft {
    const sessionId = this.requireSession();
    if (messageId.trim().length === 0) {
      throw new MediaFailure('image_invalid');
    }
    const result: Array<Attachment> = [];
    for (let index = 0; index < this.attachments.length; index += 1) {
      const image = this.attachments[index];
      result.push({
        id: image.id,
        messageId: messageId,
        origin: image.origin,
        mimeType: image.mimeType,
        normalizedPath: image.normalizedPath,
        thumbnailPath: image.thumbnailPath,
        width: image.width,
        height: image.height,
        byteSize: image.byteSize,
        createdAt: image.createdAt
      });
    }
    this.attachments = [];
    this.sessionId = undefined;
    return { sessionId: sessionId, attachments: result };
  }

  /** Restores ownership after the database transaction rejects a send. */
  async restore(finalized: FinalizedAttachmentDraft): Promise<void> {
    if (this.sessionId !== undefined || finalized.sessionId.trim().length === 0 ||
      finalized.attachments.length > MAX_DRAFT_ATTACHMENTS) {
      throw new MediaFailure('image_invalid');
    }
    const restored: Array<NormalizedImage> = [];
    for (let index = 0; index < finalized.attachments.length; index += 1) {
      const attachment = finalized.attachments[index];
      restored.push({
        id: attachment.id,
        origin: attachment.origin,
        mimeType: attachment.mimeType,
        normalizedPath: attachment.normalizedPath,
        thumbnailPath: attachment.thumbnailPath,
        width: attachment.width,
        height: attachment.height,
        byteSize: attachment.byteSize,
        createdAt: attachment.createdAt
      });
    }
    this.sessionId = finalized.sessionId;
    this.attachments = restored;
  }

  private async add(result: MediaAcquisitionResult): Promise<MediaAcquisitionResult> {
    if (result.kind !== 'added') {
      return result;
    }
    if (this.attachments.length + result.attachments.length > MAX_DRAFT_ATTACHMENTS) {
      // The acquisition service has already prevented this. Keep this second
      // guard deterministic if an injected gateway is faulty.
      for (let index = 0; index < result.attachments.length; index += 1) {
        await removeAttachmentFiles(this.files, result.attachments[index]);
      }
      return { kind: 'limitReached', attachments: [] };
    }
    for (let index = 0; index < result.attachments.length; index += 1) {
      this.attachments.push(result.attachments[index]);
    }
    return result;
  }

  private requireSession(): string {
    if (this.sessionId === undefined) {
      throw new MediaFailure('image_invalid');
    }
    return this.sessionId;
  }
}

async function removeAttachmentFiles(files: MediaCacheGateway, attachment: NormalizedImage): Promise<void> {
  try {
    await files.remove(attachment.normalizedPath);
  } catch (_) {}
  if (attachment.thumbnailPath !== undefined) {
    try {
      await files.remove(attachment.thumbnailPath);
    } catch (_) {}
  }
}
