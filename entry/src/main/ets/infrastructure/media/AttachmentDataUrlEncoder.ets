import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { Attachment } from '../../domain/chat/ChatEntities';
import { AttachmentRequestImagePort, RequestImageData } from '../../domain/ports/ChatPorts';
import { MAX_NORMALIZED_IMAGE_BYTES } from '../../domain/media/MediaPolicies';
import { validateAttachmentRelativePath } from '../persistence/PersistenceContracts';
import { readExactFileBytes, SyncFileChunkReader } from './SyncFileReadPolicy';

const MAX_REQUEST_IMAGES: number = 4;

/**
 * Reads only normalized sandbox files immediately before one network request.
 * The generated base64 strings are returned to the caller and are never saved,
 * logged, or retained by this adapter after encode() settles.
 */
export class AttachmentDataUrlEncoder implements AttachmentRequestImagePort {
  private readonly filesDir: string;

  constructor(context: common.Context) {
    this.filesDir = context.filesDir;
  }

  async encode(attachments: Array<Attachment>): Promise<Array<RequestImageData>> {
    if (attachments.length > MAX_REQUEST_IMAGES) {
      throw new Error('too many request images');
    }
    const result: Array<RequestImageData> = [];
    for (let index = 0; index < attachments.length; index += 1) {
      const attachment = attachments[index];
      const bytes = this.readNormalizedImage(attachment);
      const helper = new util.Base64Helper();
      result.push({
        dataUrl: 'data:' + attachment.mimeType + ';base64,' + helper.encodeToStringSync(new Uint8Array(bytes))
      });
    }
    return result;
  }

  private readNormalizedImage(attachment: Attachment): ArrayBuffer {
    if ((attachment.mimeType !== 'image/jpeg' && attachment.mimeType !== 'image/png') ||
      !Number.isInteger(attachment.byteSize) || attachment.byteSize < 1 ||
      attachment.byteSize > MAX_NORMALIZED_IMAGE_BYTES) {
      throw new Error('invalid normalized image metadata');
    }
    const relativePath = validateAttachmentRelativePath(attachment.normalizedPath);
    const file = fileIo.openSync(this.filesDir + '/' + relativePath, fileIo.OpenMode.READ_ONLY);
    try {
      const size = fileIo.statSync(file.fd).size;
      if (size !== attachment.byteSize || size < 1 || size > MAX_NORMALIZED_IMAGE_BYTES) {
        throw new Error('invalid normalized image length');
      }
      return readExactFileBytes(new FileIoSyncChunkReader(file.fd), size);
    } finally {
      fileIo.closeSync(file);
    }
  }
}

class FileIoSyncChunkReader implements SyncFileChunkReader {
  private readonly fd: number;

  constructor(fd: number) {
    this.fd = fd;
  }

  read(maximumBytes: number): ArrayBuffer {
    const buffer = new ArrayBuffer(maximumBytes);
    const bytesRead = fileIo.readSync(this.fd, buffer, { length: maximumBytes });
    if (!Number.isInteger(bytesRead) || bytesRead < 0 || bytesRead > maximumBytes) {
      throw new Error('invalid normalized image read count');
    }
    return bytesRead === maximumBytes ? buffer : buffer.slice(0, bytesRead);
  }
}
