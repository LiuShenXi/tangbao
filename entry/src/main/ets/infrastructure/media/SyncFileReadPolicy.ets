/**
 * Kit-free exact-read policy used by request-only attachment encoding. A file
 * read is allowed to return fewer bytes than requested, so callers must keep
 * reading until the validated metadata length is completely filled.
 */
export interface SyncFileChunkReader {
  read(maximumBytes: number): ArrayBuffer;
}

export function readExactFileBytes(reader: SyncFileChunkReader, expectedBytes: number): ArrayBuffer {
  if (!Number.isInteger(expectedBytes) || expectedBytes < 1) {
    throw new Error('invalid exact read length');
  }
  const result = new ArrayBuffer(expectedBytes);
  const target = new Uint8Array(result);
  let offset = 0;
  while (offset < expectedBytes) {
    const chunk = reader.read(expectedBytes - offset);
    if (chunk.byteLength < 1 || chunk.byteLength > expectedBytes - offset) {
      throw new Error('normalized image read was incomplete');
    }
    target.set(new Uint8Array(chunk), offset);
    offset += chunk.byteLength;
  }
  return result;
}
