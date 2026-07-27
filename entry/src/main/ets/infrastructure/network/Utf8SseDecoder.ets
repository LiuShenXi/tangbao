import { util } from '@kit.ArkTS';

export interface SseFrame {
  eventName?: string;
  data: string;
  done: boolean;
}

/**
 * Decodes NetworkKit byte callbacks without assuming a chunk is a UTF-8 code
 * point, SSE line, or SSE event boundary. Invalid byte sequences are replaced
 * by TextDecoder and subsequently rejected safely by the JSON boundary.
 */
export class Utf8SseDecoder {
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false, ignoreBOM: true });
  private pendingLine: string = '';
  private eventName: string | undefined = undefined;
  private dataLines: Array<string> = [];

  push(chunk: ArrayBuffer): Array<SseFrame> {
    const text = this.decoder.decodeToString(new Uint8Array(chunk), { stream: true });
    return this.consume(text, false);
  }

  /**
   * `http.request()` has already decoded a complete textual response. Keep
   * its SSE framing on this same boundary rather than giving a second caller
   * its own line parser.
   */
  pushText(text: string): Array<SseFrame> {
    return this.consume(text, false);
  }

  finish(): Array<SseFrame> {
    const text = this.decoder.decodeToString(new Uint8Array(0), { stream: false });
    return this.consume(text, true);
  }

  private consume(text: string, final: boolean): Array<SseFrame> {
    const frames: Array<SseFrame> = [];
    const combined = this.pendingLine + text;
    this.pendingLine = '';
    let lineStart = 0;
    let index = 0;

    while (index < combined.length) {
      const character = combined.charAt(index);
      if (character !== '\n' && character !== '\r') {
        index += 1;
        continue;
      }
      if (character === '\r' && index + 1 === combined.length && !final) {
        this.pendingLine = combined.substring(lineStart);
        return frames;
      }
      this.acceptLine(combined.substring(lineStart, index), frames);
      if (character === '\r' && index + 1 < combined.length && combined.charAt(index + 1) === '\n') {
        index += 2;
      } else {
        index += 1;
      }
      lineStart = index;
    }

    if (final) {
      if (lineStart < combined.length) {
        this.acceptLine(combined.substring(lineStart), frames);
      }
      this.dispatch(frames);
    } else {
      this.pendingLine = combined.substring(lineStart);
    }
    return frames;
  }

  private acceptLine(line: string, frames: Array<SseFrame>): void {
    if (line.length === 0) {
      this.dispatch(frames);
      return;
    }
    if (line.charAt(0) === ':') {
      return;
    }
    const separator = line.indexOf(':');
    const field = separator < 0 ? line : line.substring(0, separator);
    let value = separator < 0 ? '' : line.substring(separator + 1);
    if (value.charAt(0) === ' ') {
      value = value.substring(1);
    }
    if (field === 'event') {
      this.eventName = value;
      return;
    }
    if (field === 'data') {
      this.dataLines.push(value);
    }
  }

  private dispatch(frames: Array<SseFrame>): void {
    if (this.dataLines.length === 0) {
      this.eventName = undefined;
      return;
    }
    const data = this.dataLines.join('\n');
    frames.push({
      eventName: this.eventName,
      data: data,
      done: data.trim() === '[DONE]'
    });
    this.eventName = undefined;
    this.dataLines = [];
  }
}
