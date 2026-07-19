import { ChatRequestContract, RequestCancellation, ResponsesNetworkPort, ResponseStreamObserver } from '../../domain/ports/ChatPorts';
import { ResponsesStreamTransport } from './ResponsesStreamTransport';

/**
 * F3's domain-safe stream port. Image encoding is intentionally not present:
 * Image Data URLs are supplied by ChatOrchestrator's ephemeral request port.
 * Connection testing remains ConnectionProbe's responsibility, rather than
 * becoming a second streaming concern.
 */
export class ResponsesNetworkAdapter implements ResponsesNetworkPort {
  private readonly transport: ResponsesStreamTransport;

  constructor(transport: ResponsesStreamTransport) {
    this.transport = transport;
  }

  async stream(request: ChatRequestContract, observer: ResponseStreamObserver): Promise<RequestCancellation> {
    return await this.transport.stream({
      baseUrl: request.baseUrl,
      selection: request.selection,
      history: request.history,
      currentMessage: request.currentMessage,
      currentImages: request.currentImages,
      assistantMessageId: request.assistantMessageId,
      webSearchEnabled: request.webSearchEnabled
    }, observer);
  }
}
