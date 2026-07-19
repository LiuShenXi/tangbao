import { http } from '@kit.NetworkKit';
import { HttpStreamStart, HttpStreamingGateway, HttpStreamingRequest } from './ResponsesStreamTransport';

/**
 * Native NetworkKit adapter. It deliberately supplies no custom CA, client
 * certificate, or TLS override, leaving HTTPS certificate validation to the
 * operating system trust store.
 */
export class NetworkKitStreamingGateway implements HttpStreamingGateway {
  create(): HttpStreamingRequest {
    return new NetworkKitStreamingRequest(http.createHttp());
  }
}

class NetworkKitStreamingRequest implements HttpStreamingRequest {
  private readonly request: http.HttpRequest;

  constructor(request: http.HttpRequest) {
    this.request = request;
  }

  onHeadersReceive(listener: () => void): void {
    this.request.on('headersReceive', (_headers: Object): void => listener());
  }

  onDataReceive(listener: (chunk: ArrayBuffer) => void): void {
    this.request.on('dataReceive', listener);
  }

  onDataEnd(listener: () => void): void {
    this.request.on('dataEnd', listener);
  }

  async requestInStream(start: HttpStreamStart): Promise<number> {
    return await this.request.requestInStream(start.url, {
      method: http.RequestMethod.POST,
      extraData: start.body,
      usingCache: start.usingCache,
      connectTimeout: start.connectTimeoutMs,
      readTimeout: start.readTimeoutMs,
      header: {
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
        'Authorization': start.authorization
      }
    });
  }

  destroy(): void {
    this.request.destroy();
  }
}
