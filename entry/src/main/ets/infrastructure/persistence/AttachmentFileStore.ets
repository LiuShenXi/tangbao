import { common } from '@kit.AbilityKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { AttachmentOrigin } from '../../domain/chat/ChatEntities';
import { MediaStagingGateway, NormalizedImageFileGateway, StagedImage } from '../media/MediaContracts';
import { AsyncFileChunkReader, AsyncFileChunkWriter, copyBoundedAsyncBytes } from './AsyncFileCopyPolicy';
import { ATTACHMENTS_DIRECTORY, AttachmentFileGateway, validateAttachmentRelativePath } from './PersistenceContracts';

const STAGING_DIRECTORY: string = 'staging';
const MAX_STAGING_BYTES: number = 64 * 1024 * 1024;
const PICKER_OPEN_ATTEMPTS: number = 3;
const PICKER_OPEN_RETRY_DELAY_MS: number = 20;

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
      const sourceFile = await this.openPickerSource(uri);
      source = sourceFile;
      const destinationFile = await fileIo.open(
        staged.absolutePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
      );
      destination = destinationFile;
      const reader: AsyncFileChunkReader = new FileIoPickerReader(sourceFile);
      const writer: AsyncFileChunkWriter = new FileIoPickerWriter(destinationFile);
      const stagedBytes = await copyBoundedAsyncBytes(reader, writer, MAX_STAGING_BYTES);
      if (stagedBytes < 1) {
        throw new Error('picker source cannot be staged safely');
      }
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
          await fileIo.close(destination);
        } catch (_) {}
      }
      if (source !== undefined) {
        try {
          await fileIo.close(source);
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

  /**
   * PhotoViewPicker documentation uses the asynchronous URI opener. Retry it
   * briefly for grant propagation, then retain the observed API-24 descriptor
   * compatibility path for devices where AccessCore rejects async open only.
   */
  private async openPickerSource(uri: string): Promise<fileIo.File> {
    for (let attempt = 0; attempt < PICKER_OPEN_ATTEMPTS; attempt += 1) {
      try {
        return await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
      } catch (_) {
        if (attempt + 1 < PICKER_OPEN_ATTEMPTS) {
          await delay(PICKER_OPEN_RETRY_DELAY_MS);
        }
      }
    }
    try {
      return fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    } catch (_) {
      throw new Error('picker source cannot be opened');
    }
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

class FileIoPickerReader implements AsyncFileChunkReader {
  private readonly file: fileIo.File;

  constructor(file: fileIo.File) {
    this.file = file;
  }

  async read(buffer: ArrayBuffer): Promise<number> {
    return await fileIo.read(this.file.fd, buffer);
  }
}

class FileIoPickerWriter implements AsyncFileChunkWriter {
  private readonly file: fileIo.File;

  constructor(file: fileIo.File) {
    this.file = file;
  }

  async write(buffer: ArrayBuffer, offset: number, length: number): Promise<number> {
    // CoreFileKit's offset is a file position, not a buffer position. The
    // bounded-copy policy uses a buffer offset, so slice only a partial tail.
    const bytes = offset === 0 && length === buffer.byteLength ? buffer : buffer.slice(offset, offset + length);
    return await fileIo.write(this.file.fd, bytes);
  }
}

function safePathSegment(value: string): void {
  if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$/.test(value)) {
    throw new Error('unsafe attachment path segment');
  }
}

async function delay(milliseconds: number): Promise<void> {
  await new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, milliseconds);
  });
}
