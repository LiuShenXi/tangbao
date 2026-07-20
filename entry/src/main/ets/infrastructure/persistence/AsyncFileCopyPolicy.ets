/**
 * Keeps PhotoViewPicker staging bounded even when a content URI cannot report
 * a reliable file size. This module intentionally has no Kit import so its
 * partial-read/partial-write contract can be covered outside a device.
 */
export const PICKER_COPY_CHUNK_BYTES: number = 256 * 1024;

export interface AsyncFileChunkReader {
  read(buffer: ArrayBuffer): Promise<number>;
}

export interface AsyncFileChunkWriter {
  write(buffer: ArrayBuffer, offset: number, length: number): Promise<number>;
}

/**
 * Copies until the reader reports EOF, rejecting malformed counts, partial
 * writes that make no progress, empty sources, and sources beyond the caller's
 * explicit limit. The returned count is the authoritative staged byte size.
 */
export async function copyBoundedAsyncBytes(
  reader: AsyncFileChunkReader,
  writer: AsyncFileChunkWriter,
  maximumBytes: number,
  chunkBytes: number = PICKER_COPY_CHUNK_BYTES
): Promise<number> {
  if (!Number.isInteger(maximumBytes) || maximumBytes < 1 || !Number.isInteger(chunkBytes) || chunkBytes < 1) {
    throw new Error('invalid bounded copy limits');
  }
  const buffer = new ArrayBuffer(chunkBytes);
  let copiedBytes = 0;
  while (true) {
    const bytesRead = await reader.read(buffer);
    if (!Number.isInteger(bytesRead) || bytesRead < 0 || bytesRead > buffer.byteLength) {
      throw new Error('invalid picker read count');
    }
    if (bytesRead === 0) {
      break;
    }
    if (bytesRead > maximumBytes - copiedBytes) {
      throw new Error('picker source exceeds staging limit');
    }
    let writtenBytes = 0;
    while (writtenBytes < bytesRead) {
      const bytesWritten = await writer.write(buffer, writtenBytes, bytesRead - writtenBytes);
      if (!Number.isInteger(bytesWritten) || bytesWritten < 1 || bytesWritten > bytesRead - writtenBytes) {
        throw new Error('invalid picker write count');
      }
      writtenBytes += bytesWritten;
    }
    copiedBytes += bytesRead;
  }
  if (copiedBytes < 1) {
    throw new Error('picker source is empty');
  }
  return copiedBytes;
}
