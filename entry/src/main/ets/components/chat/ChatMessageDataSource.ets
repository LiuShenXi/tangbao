import { listChangeFor, ChatListChange } from '../../application/chat/ChatUiContracts';
import { ChatMessage } from '../../domain/chat/ChatEntities';

/**
 * LazyForEach data source with message IDs as the only identity. During a
 * stream the orchestrator replaces just the last assistant record, so this
 * emits one onDataChange rather than reloading a long conversation.
 */
export class ChatMessageDataSource implements IDataSource {
  private messages: Array<ChatMessage> = [];
  private readonly listeners: Array<DataChangeListener> = [];
  /** Request status is not message content, but it still needs a row rebind. */
  private activeMessageId: string = '';
  private activeStatus: string = '';
  private activePresentationRevision: number = 0;

  totalCount(): number {
    return this.messages.length;
  }

  getData(index: number): ChatMessage {
    return this.messages[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  stableId(message: ChatMessage): string {
    return message.id;
  }

  /**
   * API 24 LazyForEach does not reliably rebind an updated object into the
   * existing child when its key stays unchanged. The presentation revision
   * therefore remains in the key so live text is visible, but the active row
   * renders only lightweight Text; the native Markdown component is created
   * once after terminal status.
   */
  renderKey(message: ChatMessage): string {
    const summaryLength = message.reasoningSummary === undefined ? 0 : message.reasoningSummary.length;
    const presentationRevision = message.id === this.activeMessageId ? this.activePresentationRevision : 0;
    return message.id + ':' + message.status + ':' + message.updatedAt.toString() + ':' + message.text.length.toString() + ':' + summaryLength.toString() + ':' + presentationRevision.toString();
  }

  snapshot(): Array<ChatMessage> {
    return this.messages.slice();
  }

  sync(nextMessages: Array<ChatMessage>, activeMessageId: string = '', activeStatus: string = ''): ChatListChange {
    const messageChange = listChangeFor(this.messages, nextMessages);
    const presentationChanged = this.activeMessageId !== activeMessageId || this.activeStatus !== activeStatus;
    this.messages = nextMessages.slice();
    this.activeMessageId = activeMessageId;
    this.activeStatus = activeStatus;
    if (presentationChanged) {
      this.activePresentationRevision += 1;
    }
    const change: ChatListChange = messageChange.kind === 'none' && presentationChanged && nextMessages.length > 0
      ? { kind: 'last', index: nextMessages.length - 1 }
      : messageChange;
    this.notify(change);
    return change;
  }

  private notify(change: ChatListChange): void {
    for (let index = 0; index < this.listeners.length; index += 1) {
      const listener = this.listeners[index];
      if (change.kind === 'last' && change.index !== undefined) {
        listener.onDataChange(change.index);
      } else if (change.kind === 'append' && change.index !== undefined) {
        listener.onDataAdd(change.index);
      } else if (change.kind === 'reload') {
        listener.onDataReloaded();
      }
    }
  }
}
