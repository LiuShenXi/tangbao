import { common } from '@kit.AbilityKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { AttachmentOrigin } from '../../domain/chat/ChatEntities';
import { MediaStagingGateway, NormalizedImageFileGateway, StagedImage } from '../media/MediaContracts';
import { ATTACHMENTS_DIRECTORY, AttachmentFileGateway, validateAttachmentRelativePath } from './PersistenceContracts';

const STAGING_DIRECTORY: string = 'staging';
const MAX_STAGING_BYTES: number = 64 * 1024 * 1024;

/**
 * The sole filesDir attachment owner. All callers receive relative paths
 * confined to attachments/; picker URIs are copied to controlled staging
 * before any decode work begins.
 */
export class AttachmentFileStore implements AttachmentFileGateway, MediaStagingGateway, NormalizedImageFileGateway {
  private readonly filesDir: string;

  constructor(context: common.Context) {
    this.filesDir = context.filesDir;
  }

  async remove(relativePath: string): Promise<void> {
    const absolutePath = this.resolve(relativePath);
    const exists = await fileIo.access(absolutePath);
    if (!exists) {
      return;
    }
    await fileIo.unlink(absolutePath);
  }

  attachmentDirectory(): string {
    return this.filesDir + '/' + ATTACHMENTS_DIRECTORY;
  }

  async copyPickerUri(uri: string, sessionId: string, attachmentId: string): Promise<StagedImage> {
    const staged = await this.createStaging(sessionId, attachmentId, 'photo');
    let source: fileIo.File | undefined = undefined;
    let destination: fileIo.File | undefined = undefined;
    try {
      source = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      const sourceSize = fileIo.statSync(source.fd).size;
      if (!Number.isInteger(sourceSize) || sourceSize < 1 || sourceSize > MAX_STAGING_BYTES) {
        throw new Error('picker source cannot be staged safely');
      }
      destination = fileIo.openSync(
        staged.absolutePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
      );
      const bytes = new ArrayBuffer(sourceSize);
      fileIo.readSync(source.fd, bytes);
      fileIo.writeSync(destination.fd, bytes);
      return staged;
    } catch (error) {
      await this.removeQuietly(staged.relativePath);
      if (error instanceof Error) {
        throw error;
      }
      throw new Error('picker staging failed');
    } finally {
      if (destination !== undefined) {
        try {
          fileIo.closeSync(destination);
        } catch (_) {}
      }
      if (source !== undefined) {
        try {
          fileIo.closeSync(source);
        } catch (_) {}
      }
    }
  }

  async createCameraStaging(sessionId: string, attachmentId: string): Promise<StagedImage> {
    return this.createStaging(sessionId, attachmentId, 'camera');
  }

  toFileUri(absolutePath: string): string {
    if (!absolutePath.startsWith(this.filesDir + '/')) {
      throw new Error('camera save location is outside filesDir');
    }
    return fileUri.getUriFromPath(absolutePath);
  }

  async writeNormalized(sessionId: string, attachmentId: string, extension: 'jpg' | 'png', bytes: ArrayBuffer): Promise<string> {
    return this.writeOutput(sessionId, attachmentId + '.' + extension, bytes);
  }

  async writeThumbnail(sessionId: string, attachmentId: string, extension: 'jpg' | 'png', bytes: ArrayBuffer): Promise<string> {
    return this.writeOutput(sessionId, attachmentId + '-thumb.' + extension, bytes);
  }

  private resolve(relativePath: string): string {
    return this.filesDir + '/' + validateAttachmentRelativePath(relativePath);
  }

  private async createStaging(sessionId: string, attachmentId: string, origin: AttachmentOrigin): Promise<StagedImage> {
    safePathSegment(sessionId);
    safePathSegment(attachmentId);
    const relativePath = ATTACHMENTS_DIRECTORY + '/' + STAGING_DIRECTORY + '/' + attachmentId + '.tmp';
    const absolutePath = this.resolve(relativePath);
    await this.ensureDirectory(this.attachmentDirectory() + '/' + STAGING_DIRECTORY);
    const file = await fileIo.open(absolutePath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      // CameraPicker requires that saveUri already exists and is writable.
    } finally {
      await fileIo.close(file);
    }
    return { id: attachmentId, origin: origin, relativePath: relativePath, absolutePath: absolutePath, createdAt: Date.now() };
  }

  private async writeOutput(sessionId: string, filename: string, bytes: ArrayBuffer): Promise<string> {
    safePathSegment(sessionId);
    if (!/^[A-Za-z0-9_-]+(?:-thumb)?\.(?:jpg|png)$/.test(filename)) {
      throw new Error('invalid attachment file name');
    }
    const relativePath = ATTACHMENTS_DIRECTORY + '/' + sessionId + '/' + filename;
    const absolutePath = this.resolve(relativePath);
    await this.ensureDirectory(this.attachmentDirectory() + '/' + sessionId);
    const file = await fileIo.open(absolutePath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      await fileIo.write(file.fd, bytes);
    } finally {
      await fileIo.close(file);
    }
    return relativePath;
  }

  private async ensureDirectory(path: string): Promise<void> {
    if (!(await fileIo.access(path))) {
      await fileIo.mkdir(path, true);
    }
  }

  private async removeQuietly(relativePath: string): Promise<void> {
    try {
      await this.remove(relativePath);
    } catch (_) {}
  }
}

function safePathSegment(value: string): void {
  if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$/.test(value)) {
    throw new Error('unsafe attachment path segment');
  }
}
