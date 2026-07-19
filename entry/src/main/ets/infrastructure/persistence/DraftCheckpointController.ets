import { DRAFT_CHECKPOINT_DELAY_MS } from './PersistenceContracts';

export interface AssistantDraftWriter {
  checkpointAssistantDraft(messageId: string, ownerId: string, text: string, updatedAt: number): Promise<void>;
}

export interface ScheduledDraftTask {
  cancel(): void;
}

export interface DraftCheckpointScheduler {
  schedule(delayMs: number, task: () => void): ScheduledDraftTask;
}

class SystemScheduledDraftTask implements ScheduledDraftTask {
  private readonly timerId: number;

  constructor(timerId: number) {
    this.timerId = timerId;
  }

  cancel(): void {
    clearTimeout(this.timerId);
  }
}

interface DraftState {
  ownerId: string;
  text: string;
  updatedAt: number;
  revision: number;
  cancelled: boolean;
  timer: ScheduledDraftTask | undefined;
  tail: Promise<void>;
}

/** Default scheduler, separated so coalescing and cancellation are deterministic in tests. */
export class SystemDraftCheckpointScheduler implements DraftCheckpointScheduler {
  schedule(delayMs: number, task: () => void): ScheduledDraftTask {
    const timerId = setTimeout(task, delayMs);
    return new SystemScheduledDraftTask(timerId);
  }
}

/**
 * Retains only the latest in-memory snapshot and writes it every 750 ms. Each
 * persistence operation is an UPDATE-only repository call, so cancelling or
 * deleting a session cannot resurrect its assistant record.
 */
export class DraftCheckpointController {
  private readonly writer: AssistantDraftWriter;
  private readonly scheduler: DraftCheckpointScheduler;
  private readonly states: Map<string, DraftState> = new Map<string, DraftState>();

  constructor(writer: AssistantDraftWriter, scheduler: DraftCheckpointScheduler = new SystemDraftCheckpointScheduler()) {
    this.writer = writer;
    this.scheduler = scheduler;
  }

  update(messageId: string, ownerId: string, text: string, updatedAt: number): void {
    const state = this.getOrCreate(messageId, ownerId, text, updatedAt);
    if (state.ownerId !== ownerId) {
      this.cancel(messageId);
      return this.update(messageId, ownerId, text, updatedAt);
    }
    state.text = text;
    state.updatedAt = updatedAt;
    state.revision += 1;
    if (state.timer === undefined) {
      state.timer = this.scheduler.schedule(DRAFT_CHECKPOINT_DELAY_MS, (): void => {
        this.fireTimer(messageId, state);
      });
    }
  }

  async flush(messageId: string, ownerId: string, text: string, updatedAt: number): Promise<void> {
    const state = this.getOrCreate(messageId, ownerId, text, updatedAt);
    if (state.ownerId !== ownerId) {
      this.cancel(messageId);
      return await this.flush(messageId, ownerId, text, updatedAt);
    }
    state.text = text;
    state.updatedAt = updatedAt;
    state.revision += 1;
    if (state.timer !== undefined) {
      state.timer.cancel();
      state.timer = undefined;
    }
    const revision = state.revision;
    await this.queueWrite(messageId, state, revision, text, updatedAt);
    if (this.states.get(messageId) === state && state.revision === revision) {
      this.states.delete(messageId);
    }
  }

  cancel(messageId: string): void {
    const state = this.states.get(messageId);
    if (state === undefined) {
      return;
    }
    state.cancelled = true;
    state.revision += 1;
    if (state.timer !== undefined) {
      state.timer.cancel();
      state.timer = undefined;
    }
    this.states.delete(messageId);
  }

  cancelAll(): void {
    const messageIds: Array<string> = [];
    this.states.forEach((_: DraftState, messageId: string): void => {
      messageIds.push(messageId);
    });
    for (let index = 0; index < messageIds.length; index += 1) {
      this.cancel(messageIds[index]);
    }
  }

  private getOrCreate(messageId: string, ownerId: string, text: string, updatedAt: number): DraftState {
    const existing = this.states.get(messageId);
    if (existing !== undefined) {
      return existing;
    }
    const state: DraftState = {
      ownerId: ownerId,
      text: text,
      updatedAt: updatedAt,
      revision: 0,
      cancelled: false,
      timer: undefined,
      tail: Promise.resolve()
    };
    this.states.set(messageId, state);
    return state;
  }

  private fireTimer(messageId: string, state: DraftState): void {
    if (this.states.get(messageId) !== state || state.cancelled) {
      return;
    }
    state.timer = undefined;
    const revision = state.revision;
    const text = state.text;
    const updatedAt = state.updatedAt;
    void this.queueWrite(messageId, state, revision, text, updatedAt);
  }

  private async queueWrite(
    messageId: string,
    state: DraftState,
    revision: number,
    text: string,
    updatedAt: number
  ): Promise<void> {
    state.tail = state.tail.then(async (): Promise<void> => {
      if (state.cancelled || this.states.get(messageId) !== state || state.revision !== revision) {
        return;
      }
      await this.writer.checkpointAssistantDraft(messageId, state.ownerId, text, updatedAt);
    });
    return state.tail;
  }
}
