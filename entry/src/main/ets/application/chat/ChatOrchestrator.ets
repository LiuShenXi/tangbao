import { reduceRequestState } from '../RequestStateReducer';
import { Attachment, ChatMessage, ChatSession, NormalizedImage, ResponseStreamEvent, SearchAction, SearchSource, TokenUsage, ToolActivity } from '../../domain/chat/ChatEntities';
import { deriveSessionTitle, selectRecentConversationTurns } from '../../domain/chat/ConversationPolicy';
import { appError, AppError } from '../../domain/common/AppError';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ModelKind, ModelSelection, ReasoningEffort, resolveModelSelection } from '../../domain/model/ModelProfile';
import {
  ChatRepositoryPort,
  AttachmentRequestImagePort,
  ChatRuntimeLifecyclePort,
  ChatRuntimeSettings,
  ChatRuntimeSettingsPort,
  RelayChatPort,
  RequestImageData
} from '../../domain/ports/ChatPorts';
import { RelayEvent, RelayEventObserver, RelayHistoryTurn, RelayJobBinding, RelayOperationFailure, RelaySubmissionCandidate, RelaySubscription } from '../../domain/relay/RelayContracts';
import { initialRequestState, RequestAction, RequestState } from '../../domain/request/RequestState';
import { DraftCheckpointController } from '../../infrastructure/persistence/DraftCheckpointController';
import { PersistenceFailure } from '../../infrastructure/persistence/PersistenceContracts';
import { PreferencesFailure } from '../../infrastructure/preferences/PreferencePolicy';
import { ConfigurationFailure } from '../configuration/ConfigurationContracts';
import { ComposerAttachmentDraftPort, FinalizedAttachmentDraft } from '../media/AttachmentDraftService';
import { MediaAcquisitionResult } from '../media/MediaAcquisitionService';
import { MediaFailure } from '../../domain/media/MediaPolicies';

export const CHAT_UI_UPDATE_DELAY_MS: number = 50;
const RELAY_LOG_DOMAIN: number = 0x5442;
const RELAY_LOG_TAG: string = 'TangbaoRelay';

export interface ChatClock {
  now(): number;
}

export interface ChatIdGenerator {
  next(): string;
}

export interface ScheduledChatUiUpdate {
  cancel(): void;
}

/** Separate scheduler makes the 50 ms publishing contract deterministic. */
export interface ChatUiScheduler {
  schedule(delayMs: number, task: () => void): ScheduledChatUiUpdate;
}

export interface ChatViewState {
  session?: ChatSession;
  messages: Array<ChatMessage>;
  request: RequestState;
  /** Persisted normalized attachment metadata projected by user message id. */
  messageAttachments: Array<Attachment>;
  /** Typed source records projected by message id for both live and reopened replies. */
  messageSources: Array<SearchSource>;
  /** Safe structured tool progress projected by assistant message, including reopened rows. */
  messageActivities: Array<ToolActivity>;
  selection?: ModelSelection;
  /** Safe projection of models with a stored credential; never contains a key. */
  availableModelKinds: Array<ModelKind>;
  /** True when older completed turns were deliberately omitted from this request. */
  contextTruncated: boolean;
}

export interface ChatSendInput {
  text: string;
  sessionId?: string;
  modelKind?: ModelKind;
  effort?: ReasoningEffort;
}

export interface ChatSelectionInput {
  modelKind: ModelKind;
  /** Omitted only when switching model: its saved per-model effort is restored. */
  effort?: ReasoningEffort;
}

/** Process-local composer state and request encoding stay outside ArkUI pages. */
export interface ChatMediaComposer {
  draft: ComposerAttachmentDraftPort;
  imageEncoder: AttachmentRequestImagePort;
}

interface ActiveRun {
  id: string;
  ownerId: string;
  session: ChatSession;
  user: ChatMessage;
  assistant: ChatMessage;
  selection: ModelSelection;
  history: Array<ChatMessage>;
  attachments: Array<Attachment>;
  text: string;
  sources: Array<SearchSource>;
  activities: Array<ToolActivity>;
  usage?: TokenUsage;
  clientTurnId: string;
  binding?: RelayJobBinding;
  subscription?: RelaySubscription;
  webSearchEnabled: boolean;
  searchFallbackUsed: boolean;
  acceptingEvents: boolean;
  finishing: boolean;
  cancelRequested: boolean;
}

interface PendingSend {
  id: string;
  hasDraftAttachments: boolean;
  cancelRequested: boolean;
}

class ActiveRunObserver implements RelayEventObserver {
  private readonly orchestrator: ChatOrchestrator;
  private readonly run: ActiveRun;

  constructor(orchestrator: ChatOrchestrator, run: ActiveRun) {
    this.orchestrator = orchestrator;
    this.run = run;
  }

  onEvent(event: RelayEvent): Promise<void> {
    return this.orchestrator.acceptRelayEvent(this.run, event);
  }

  onConnectionState(state: 'connected' | 'recovering' | 'offline'): void {
    this.orchestrator.acceptRelayConnectionState(this.run, state);
  }
}

class SystemChatClock implements ChatClock {
  now(): number {
    return Date.now();
  }
}

class SystemChatIdGenerator implements ChatIdGenerator {
  private nextValue = 1;

  next(): string {
    const value = Date.now().toString(36) + '-' + this.nextValue.toString(36);
    this.nextValue += 1;
    return value;
  }
}

class SystemScheduledChatUiUpdate implements ScheduledChatUiUpdate {
  private readonly timerId: number;

  constructor(timerId: number) {
    this.timerId = timerId;
  }

  cancel(): void {
    clearTimeout(this.timerId);
  }
}

export class SystemChatUiScheduler implements ChatUiScheduler {
  schedule(delayMs: number, task: () => void): ScheduledChatUiUpdate {
    return new SystemScheduledChatUiUpdate(setTimeout(task, delayMs));
  }
}

/**
 * Owns the F3 text-chat lifecycle. It receives no vault or plaintext key: the
 * transport reads credentials only at its native request boundary.
 */
export class ChatOrchestrator implements ChatRuntimeLifecyclePort {
  private readonly repository: ChatRepositoryPort;
  private readonly relay: RelayChatPort;
  private readonly settings: ChatRuntimeSettingsPort;
  private readonly checkpoints: DraftCheckpointController;
  private readonly ids: ChatIdGenerator;
  private readonly clock: ChatClock;
  private readonly uiScheduler: ChatUiScheduler;
  private readonly media: ChatMediaComposer | undefined;
  /** Provider capability is process-local: it is never written to Preferences or RDB. */
  private readonly searchUnavailableModels: Set<ModelKind> = new Set<ModelKind>();
  private state: ChatViewState = emptyViewState();
  private activeRun: ActiveRun | undefined = undefined;
  /** Local preflight remains internally distinct but always projects the existing Stop UI state. */
  private pendingSend: PendingSend | undefined = undefined;
  private eventTail: Promise<void> = Promise.resolve();
  private commandTail: Promise<void> = Promise.resolve();
  /** Startup, foreground, and future network restoration share one recovery sequence. */
  private recoveryTail: Promise<void> = Promise.resolve();
  private readonly subscribers: Map<number, (state: ChatViewState) => void> = new Map<number, (state: ChatViewState) => void>();
  private nextSubscriberId = 1;
  private pendingUiUpdate: ScheduledChatUiUpdate | undefined = undefined;
  /** A pre-send session id lets the picker use controlled paths before first text send. */
  private draftSessionId: string | undefined = undefined;

  constructor(
    repository: ChatRepositoryPort,
    relay: RelayChatPort,
    settings: ChatRuntimeSettingsPort,
    checkpoints: DraftCheckpointController,
    media: ChatMediaComposer | undefined = undefined,
    ids: ChatIdGenerator = new SystemChatIdGenerator(),
    clock: ChatClock = new SystemChatClock(),
    uiScheduler: ChatUiScheduler = new SystemChatUiScheduler()
  ) {
    this.repository = repository;
    this.relay = relay;
    this.settings = settings;
    this.checkpoints = checkpoints;
    this.media = media;
    this.ids = ids;
    this.clock = clock;
    this.uiScheduler = uiScheduler;
  }

  subscribe(listener: (state: ChatViewState) => void): () => void {
    const token = this.nextSubscriberId;
    this.nextSubscriberId += 1;
    this.subscribers.set(token, listener);
    listener(this.snapshot());
    return (): void => {
      this.subscribers.delete(token);
    };
  }

  getSnapshot(): ChatViewState {
    return this.snapshot();
  }

  /** Returns only normalized thumbnail metadata; no picker URI or Data URL reaches the page. */
  listDraftAttachments(): Array<NormalizedImage> {
    return this.media === undefined ? [] : this.media.draft.list();
  }

  async addDraftPhotos(): Promise<MediaAcquisitionResult> {
    return await this.enqueueCommand(async (): Promise<MediaAcquisitionResult> => {
      if (this.hasActiveRequest() || !(await this.ensureComposerDraft())) {
        return { kind: 'failed', attachments: [] };
      }
      return await this.media!.draft.addPhotos();
    });
  }

  async addDraftCameraPhoto(): Promise<MediaAcquisitionResult> {
    return await this.enqueueCommand(async (): Promise<MediaAcquisitionResult> => {
      if (this.hasActiveRequest() || !(await this.ensureComposerDraft())) {
        return { kind: 'failed', attachments: [] };
      }
      return await this.media!.draft.addCameraPhoto();
    });
  }

  async removeDraftAttachment(attachmentId: string): Promise<boolean> {
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (this.hasActiveRequest() || this.media === undefined) {
        return false;
      }
      return await this.media.draft.remove(attachmentId);
    });
  }

  async openSession(sessionId: string): Promise<boolean> {
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (this.hasActiveRequest()) {
        return false;
      }
      const loaded = await this.repository.getSession(sessionId);
      if (loaded === undefined) {
        return false;
      }
      const settings = await this.settings.load();
      const selection = fallbackSelectionFor(settings, loaded.modelKind, undefined);
      if (selection === undefined) {
        return false;
      }
      if (selection.profile.kind !== settings.lastModelKind) {
        await this.settings.saveSelection(selection);
      }
      const messages = await this.repository.listMessages(sessionId);
      const attachments = await this.loadMessageAttachments(messages);
      await this.discardComposerDraft();
      this.state = {
        session: loaded,
        messages: messages,
        request: initialRequestState(),
        messageAttachments: attachments,
        messageSources: await this.repository.listSearchSources(messageIds(messages)),
        messageActivities: await this.repository.listToolActivities(messageIds(messages)),
        selection: selection,
        availableModelKinds: modelKindsFor(settings),
        contextTruncated: false
      };
      this.publish(true);
      return true;
    });
  }

  async startNewSession(): Promise<void> {
    if (this.hasActiveRequest()) {
      return;
    }
    // The header action must render an empty chat before any profile/auth
    // refresh. A ready conversation already has this safe selection in memory.
    this.publishEmptyNewSession();
    await this.enqueueCommand(async (): Promise<void> => {
      if (this.hasActiveRequest()) {
        return;
      }
      // Another idle command (for example opening a drawer row) can have
      // been queued before this one. Reassert the user's newer New Chat
      // intent after that command has settled, so it cannot republish an old
      // transcript over the synchronously cleared surface.
      this.publishEmptyNewSession();
      // The visible session switch is already complete. Draft disposal and a
      // missing bootstrap projection are best-effort follow-up work: neither
      // may turn a successful New Chat tap into a generic page error.
      try {
        await this.discardComposerDraft();
      } catch (_) {}
      // Bootstrap has no projection to reuse. It may load settings only after
      // the empty state is already visible; normal header + never waits here.
      if (this.state.selection === undefined) {
        try {
          const settings = await this.settings.load();
          const selection = fallbackSelectionFor(settings, settings.lastModelKind, undefined);
          if (selection !== undefined && selection.profile.kind !== settings.lastModelKind) {
            try {
              await this.settings.saveSelection(selection);
            } catch (_) {}
          }
          this.state = {
            session: this.state.session,
            messages: this.state.messages.slice(),
            request: this.state.request,
            messageAttachments: this.state.messageAttachments.slice(),
            messageSources: this.state.messageSources.slice(),
            messageActivities: this.state.messageActivities.slice(),
            selection: selection,
            availableModelKinds: modelKindsFor(settings),
            contextTruncated: this.state.contextTruncated
          };
          this.publish(true);
        } catch (_) {
          // Configuration has its own typed retry/error surface. New Chat
          // remains a completed local session transition even while it is
          // unavailable, so the page must not surface a request failure.
        }
      }
    });
  }

  private publishEmptyNewSession(): void {
    this.state = {
      messages: [],
      request: initialRequestState(),
      messageAttachments: [],
      messageSources: [],
      messageActivities: [],
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: false
    };
    this.publish(true);
  }

  /** Drawer projection only; messages remain loaded through openSession. */
  async listSessions(): Promise<Array<ChatSession>> {
    return await this.enqueueCommand(async (): Promise<Array<ChatSession>> => {
      const sessions = await this.repository.listSessions();
      return sessions.slice().sort((left: ChatSession, right: ChatSession): number => right.updatedAt - left.updatedAt);
    });
  }

  /** Renaming is idle-only so no stream can race its current session metadata. */
  async renameSession(sessionId: string, title: string): Promise<boolean> {
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (this.hasActiveRequest()) {
        return false;
      }
      const normalizedTitle = normalizeSessionTitle(title);
      if (normalizedTitle === undefined) {
        return false;
      }
      const session = await this.repository.getSession(sessionId);
      if (session === undefined) {
        return false;
      }
      const renamed: ChatSession = {
        id: session.id,
        title: normalizedTitle,
        modelKind: session.modelKind,
        createdAt: session.createdAt,
        updatedAt: this.clock.now()
      };
      await this.repository.saveSession(renamed);
      if (this.state.session !== undefined && this.state.session.id === sessionId) {
        this.state = {
          session: renamed,
          messages: this.state.messages.slice(),
          request: this.state.request,
          messageAttachments: this.state.messageAttachments.slice(),
          messageSources: this.state.messageSources.slice(),
          messageActivities: this.state.messageActivities.slice(),
          selection: this.state.selection,
          availableModelKinds: this.state.availableModelKinds.slice(),
          contextTruncated: this.state.contextTruncated
        };
        this.publish(true);
      }
      return true;
    });
  }

  async selectModel(input: ChatSelectionInput): Promise<boolean> {
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (this.hasActiveRequest()) {
        return false;
      }
      const settings = await this.settings.load();
      const selection = selectionFor(settings, input.modelKind, input.effort);
      if (selection === undefined) {
        return false;
      }
      await this.settings.saveSelection(selection);
      this.state = {
        // This is a next-request choice. Keep the session snapshot truthful
        // until send() atomically persists a turn for the new model.
        session: this.state.session,
        messages: this.state.messages.slice(),
        request: this.state.request,
        messageAttachments: this.state.messageAttachments.slice(),
        messageSources: this.state.messageSources.slice(),
        messageActivities: this.state.messageActivities.slice(),
        selection: selection,
        availableModelKinds: modelKindsFor(settings),
        contextTruncated: this.state.contextTruncated
      };
      this.publish(true);
      return true;
    });
  }

  async send(input: ChatSendInput): Promise<boolean> {
    const hasDraftAttachments = this.hasDraftAttachments();
    if (this.hasActiveRequest() || (input.text.trim().length === 0 && !hasDraftAttachments)) {
      return false;
    }
    const pending: PendingSend = {
      id: this.ids.next(),
      hasDraftAttachments: hasDraftAttachments,
      cancelRequested: false
    };
    this.pendingSend = pending;
    this.state = {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: reduceRequestState(initialRequestState(), { kind: 'start', requestId: pending.id }),
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(true);
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (pending.cancelRequested) {
        this.clearCancelledPendingSend(pending);
        return true;
      }
      let finalized: FinalizedAttachmentDraft | undefined = undefined;
      try {
        const settings = await this.settings.load();
        const existing = input.sessionId === undefined
          ? this.state.session
          : await this.repository.getSession(input.sessionId);
        if (input.sessionId !== undefined && existing === undefined) {
          this.failPreNetwork(new PersistenceFailure('storage_failure'));
          return false;
        }
        const requestedKind = input.modelKind === undefined
          ? (this.state.selection === undefined ? (existing === undefined ? settings.lastModelKind : existing.modelKind) : this.state.selection.profile.kind)
          : input.modelKind;
        const selection = fallbackSelectionFor(settings, requestedKind, input.effort === undefined ? this.state.selection?.effort : input.effort);
        if (selection === undefined) {
          this.failPreNetwork(new ConfigurationFailure('invalid_draft'));
          return false;
        }
        await this.settings.saveSelection(selection);

        const now = this.clock.now();
        const newSessionId = this.draftSessionId === undefined ? this.ids.next() : this.draftSessionId;
        const session = existing === undefined
          ? newSession(newSessionId, input.text, selection.profile.kind, now)
          : touchSession(existing, selection.profile.kind, now);
        const persistedMessages = existing === undefined ? [] : await this.repository.listMessages(session.id);
        const persistedAttachments = existing === undefined ? [] : await this.loadMessageAttachments(persistedMessages);
        const user = userMessage(this.ids.next(), session.id, input.text, now);
        const assistant = streamingAssistant(this.ids.next(), session.id, selection, now);
        const clientTurnId = this.ids.next();
        const history = selectRecentConversationTurns(persistedMessages);
        if (pending.hasDraftAttachments) {
          if (this.media === undefined || this.draftSessionId !== session.id) {
            this.failPreNetwork(new MediaFailure('media_unavailable'));
            return false;
          }
          finalized = this.media.draft.finalize(user.id);
        }
        const attachments = finalized === undefined ? [] : finalized.attachments;
        await this.repository.createRelayTurn(session, user, assistant, attachments, clientTurnId, relayRevision(selection));
        if (finalized !== undefined) {
          this.draftSessionId = undefined;
        }
        const run = makeRun(
          pending.id, clientTurnId, session, user, assistant, selection, history, attachments,
          this.webSearchEnabledFor(selection.profile.kind)
        );
        if (!run.webSearchEnabled) {
          this.markSearchUnavailable(run);
        }
        this.activeRun = run;
        this.pendingSend = undefined;
        this.state = {
          session: session,
          messages: persistedMessages.concat([user, assistant]),
          request: reduceRequestState(initialRequestState(), {
            kind: 'start', requestId: run.id, searchUnavailable: !run.webSearchEnabled
          }),
          messageAttachments: persistedAttachments.concat(attachments),
          messageSources: this.state.messageSources.slice(),
          messageActivities: this.state.messageActivities.slice(),
          selection: selection,
          availableModelKinds: modelKindsFor(settings),
          contextTruncated: history.length < persistedMessages.length
        };
        this.publish(true);
        if (pending.cancelRequested) {
          await this.cancelRunBeforeBinding(run);
          return true;
        }
        void this.beginRelay(run);
        return true;
      } catch (error) {
        if (this.pendingSend === pending) {
          this.pendingSend = undefined;
        }
        if (finalized !== undefined && this.media !== undefined) {
          try {
            await this.media.draft.restore(finalized);
          } catch (_) {}
        }
        this.failPreNetwork(error);
        return false;
      }
    });
  }

  /** Retry failed/cancelled/interrupted replies or regenerate a completed reply without new rows. */
  async restartAssistant(assistantMessageId: string, selectionInput?: ChatSelectionInput): Promise<boolean> {
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (this.hasActiveRequest() || this.state.session === undefined) {
        return false;
      }
      const assistantIndex = findAssistantIndex(this.state.messages, assistantMessageId);
      if (assistantIndex < 0) {
        return false;
      }
      const previousAssistant = this.state.messages[assistantIndex];
      if (!canRestartMessage(previousAssistant, this.currentFailureFor(previousAssistant))) {
        return false;
      }
      const previousUser = previousUserFor(this.state.messages, assistantIndex, previousAssistant.sessionId);
      if (previousUser === undefined) {
        return false;
      }
      const settings = await this.settings.load();
      const selection = fallbackSelectionFor(
        settings,
        selectionInput === undefined ? (this.state.selection?.profile.kind ?? this.state.session.modelKind) : selectionInput.modelKind,
        selectionInput === undefined ? this.state.selection?.effort : selectionInput.effort
      );
      if (selection === undefined) {
        return false;
      }
      await this.settings.saveSelection(selection);
      const now = this.clock.now();
      const session = touchSession(this.state.session, selection.profile.kind, now);
      const assistant = streamingAssistant(previousAssistant.id, session.id, selection, now);
      const clientTurnId = this.ids.next();
      const history = selectRecentConversationTurns(excludingTurn(this.state.messages, previousUser.id, previousAssistant.id));
      if (!await this.repository.restartRelayAssistantTurn(session, previousUser, assistant, clientTurnId, relayRevision(selection))) {
        return false;
      }
      const run = makeRun(
        this.ids.next(), clientTurnId, session, previousUser, assistant, selection, history,
        await this.repository.listAttachments(previousUser.id),
        this.webSearchEnabledFor(selection.profile.kind)
      );
      if (!run.webSearchEnabled) {
        this.markSearchUnavailable(run);
      }
      this.activeRun = run;
      const messages = replaceMessage(this.state.messages, assistant);
      this.state = {
        session: session,
        messages: messages,
        request: reduceRequestState(this.state.request, {
          kind: 'retry', requestId: run.id, searchUnavailable: !run.webSearchEnabled
        }),
        messageAttachments: this.state.messageAttachments.slice(),
        messageSources: withoutSourcesForMessage(this.state.messageSources, assistant.id),
        messageActivities: withoutActivitiesForMessage(this.state.messageActivities, assistant.id),
        selection: selection,
        availableModelKinds: modelKindsFor(settings),
        contextTruncated: history.length < excludingTurn(this.state.messages, previousUser.id, previousAssistant.id).length
      };
      this.publish(true);
      void this.beginRelay(run);
      return true;
    });
  }

  async stop(): Promise<boolean> {
    const pending = this.pendingSend;
    if (pending !== undefined) {
      pending.cancelRequested = true;
      // No durable user/assistant turn exists during preflight. Restore the
      // composer immediately instead of leaving a visible Stop control while
      // queued settings work eventually observes this cancellation intent.
      this.clearCancelledPendingSend(pending);
      return true;
    }
    const run = this.activeRun;
    if (run === undefined) {
      return false;
    }
    run.cancelRequested = true;
    try {
      run.binding = await this.repository.requestRelayCancellation(run.assistant.id, run.clientTurnId, this.clock.now());
      const relayJobId = run.binding.relayJobId;
      // User cancellation is a local terminal action. Commit that durable
      // terminal row before waiting on a mobile network round trip; the saved
      // cancellation intent makes a failed/later relay cancel recoverable.
      await this.finishRun(run, 'cancelled', undefined, relayJobId !== undefined);
      if (relayJobId !== undefined) {
        void this.cancelRelayJobInBackground(relayJobId);
      }
    } catch (_) {
      this.acceptRelayConnectionState(run, 'offline');
    }
    return true;
  }

  /** Delete is explicitly idle-only; active streams must be stopped first. */
  async deleteSession(sessionId: string): Promise<boolean> {
    return await this.enqueueCommand(async (): Promise<boolean> => {
      if (this.hasActiveRequest()) {
        return false;
      }
      await this.repository.deleteSession(sessionId);
      if (this.state.session !== undefined && this.state.session.id === sessionId) {
        await this.discardComposerDraft();
        this.state = emptyViewState();
        this.publish(true);
      }
      return true;
    });
  }

  async clearAllChats(): Promise<void> {
    await this.enqueueCommand(async (): Promise<void> => {
      if (this.activeRun !== undefined) {
        this.invalidateRun(this.activeRun);
      }
      await this.discardComposerDraft();
      await this.repository.clearSessions();
      this.state = emptyViewState();
      this.publish(true);
    });
  }

  async onBackground(): Promise<void> {
    await this.enqueueCommand(async (): Promise<void> => {
      const run = this.activeRun;
      if (run === undefined) {
        return;
      }
      try {
        await this.checkpoints.flush(run.assistant.id, run.ownerId, run.text, this.clock.now());
      } catch (_) {}
      if (run.subscription !== undefined) {
        run.subscription.close();
        run.subscription = undefined;
      }
      this.dispatch(run, { kind: 'deliveryChanged', requestId: run.id, deliveryState: 'offline' });
    });
  }

  async onForeground(): Promise<void> {
    await this.resumeActiveRelayRun();
    await this.recoverRelayJobs();
  }

  /** A narrow platform connectivity callback shares the serialized recovery coordinator. */
  async onNetworkAvailable(): Promise<void> {
    await this.resumeActiveRelayRun();
    await this.recoverRelayJobs();
  }

  /** The live run is excluded from cold recovery, so resume it before that scan. */
  private async resumeActiveRelayRun(): Promise<void> {
    await this.enqueueCommand(async (): Promise<void> => {
      const run = this.activeRun;
      if (run === undefined) {
        return;
      }
      if (run.binding?.relayJobId === undefined) {
        void this.beginRelay(run);
        return;
      }
      void this.replayBoundRun(run);
    });
  }

  /** Replays bound jobs and idempotently submits only persisted unbound relay turns. */
  async recoverRelayJobs(): Promise<void> {
    const queued = this.recoveryTail.then(async (): Promise<void> => {
      try {
        await this.recoverRelayJobsNow();
      } catch (_) {
        hilog.warn(RELAY_LOG_DOMAIN, RELAY_LOG_TAG, 'stage=recovery_scan_failed');
        // The next foreground/network restoration retries the same durable
        // binding or client-turn id. Do not surface adapter detail to pages.
      }
    });
    this.recoveryTail = queued;
    await queued;
  }

  private async recoverRelayJobsNow(): Promise<void> {
    const bindings = await this.repository.listRelayJobBindings();
    hilog.info(RELAY_LOG_DOMAIN, RELAY_LOG_TAG, 'stage=recovery_scan bindings=%{public}d', bindings.length);
    for (let index = 0; index < bindings.length; index += 1) {
      const binding = bindings[index];
      if (binding.relayJobId === undefined) {
        continue;
      }
      if (this.activeRun !== undefined && this.activeRun.binding?.assistantMessageId === binding.assistantMessageId) {
        continue;
      }
      if (isTerminalRelayBinding(binding)) {
        hilog.info(RELAY_LOG_DOMAIN, RELAY_LOG_TAG, 'stage=recovery_ack state=%{public}s', binding.state);
        await this.acknowledgeTerminalBinding(binding);
        continue;
      }
      try {
        hilog.info(RELAY_LOG_DOMAIN, RELAY_LOG_TAG, 'stage=recovery_replay state=%{public}s seq=%{public}d', binding.state, binding.lastAppliedSequence);
        if (binding.cancelRequested) {
          await this.relay.cancel(binding.relayJobId);
        }
        await this.relay.replay(binding.relayJobId, binding.lastAppliedSequence, new RecoveryRelayObserver(this, binding));
      } catch (_) {
        hilog.warn(RELAY_LOG_DOMAIN, RELAY_LOG_TAG, 'stage=recovery_replay_failed state=%{public}s', binding.state);
      }
    }
    const candidates = await this.repository.listRelaySubmissionCandidates();
    hilog.info(RELAY_LOG_DOMAIN, RELAY_LOG_TAG, 'stage=recovery_submissions candidates=%{public}d', candidates.length);
    for (let index = 0; index < candidates.length; index += 1) {
      const candidate = candidates[index];
      if (this.activeRun !== undefined && this.activeRun.assistant.id === candidate.assistant.id) {
        continue;
      }
      await this.recoverRelaySubmission(candidate);
    }
  }

  private async recoverRelaySubmission(candidate: RelaySubmissionCandidate): Promise<void> {
    try {
      const uploadIds = candidate.uploadIds.length > 0
        ? candidate.uploadIds.slice()
        : await this.uploadAttachments(candidate.attachments);
      if (candidate.uploadIds.length === 0 && uploadIds.length > 0) {
        await this.repository.setRelayUploadIds(candidate.assistant.id, candidate.binding.clientTurnId, uploadIds);
      }
      const job = await this.relay.createJob({
        clientTurnId: candidate.binding.clientTurnId,
        profileKind: candidate.profileKind,
        history: relayHistory(candidate.history),
        input: candidate.user.text,
        uploadIds: uploadIds
      });
      const binding = await this.repository.bindRelayJob(candidate.assistant.id, candidate.binding.clientTurnId, job);
      await this.relay.replay(binding.relayJobId!, binding.lastAppliedSequence, new RecoveryRelayObserver(this, binding));
    } catch (_) {
      // Retain the unbound row and idempotency key for a later recovery.
    }
  }

  async acceptRecoveredRelayEvent(binding: RelayJobBinding, event: RelayEvent): Promise<void> {
    const queued = this.eventTail.then(async (): Promise<void> => {
      const applied = await this.repository.applyRelayEvent(binding, event, this.clock.now());
      if (applied.outcome !== 'applied' || !applied.terminal || applied.binding.relayJobId === undefined) {
        return;
      }
      await this.acknowledgeTerminalBinding(applied.binding);
    });
    this.eventTail = queued.catch((): void => {});
    try {
      await queued;
    } catch (_) {
      hilog.warn(
        RELAY_LOG_DOMAIN,
        RELAY_LOG_TAG,
        'stage=recovered_event_apply_failed seq=%{public}d type=%{public}s',
        event.seq,
        event.type
      );
      throw new Error('recovered relay event apply failed');
    }
  }

  async refreshConfiguration(): Promise<void> {
    await this.enqueueCommand(async (): Promise<void> => {
      const settings = await this.settings.load();
      const preferredKind = this.state.selection?.profile.kind ?? settings.lastModelKind;
      const selection = fallbackSelectionFor(settings, preferredKind, this.state.selection?.effort);
      if (selection !== undefined && selection.profile.kind !== settings.lastModelKind) {
        await this.settings.saveSelection(selection);
      }
      this.state = {
        session: this.state.session,
        messages: this.state.messages.slice(),
        request: this.state.request,
        messageAttachments: this.state.messageAttachments.slice(),
        messageSources: this.state.messageSources.slice(),
        messageActivities: this.state.messageActivities.slice(),
        selection: selection,
        availableModelKinds: modelKindsFor(settings),
        contextTruncated: this.state.contextTruncated
      };
      this.publish(true);
    });
  }

  private async beginRelay(run: ActiveRun): Promise<void> {
    try {
      if (this.shouldStopBeforeRelayWork(run)) {
        return;
      }
      const uploadIds = await this.uploadAttachments(run.attachments);
      if (this.shouldStopBeforeRelayWork(run)) {
        return;
      }
      await this.repository.setRelayUploadIds(run.assistant.id, run.clientTurnId, uploadIds);
      if (this.shouldStopBeforeRelayWork(run)) {
        return;
      }
      const job = await this.relay.createJob({
        clientTurnId: run.clientTurnId,
        profileKind: run.selection.profile.kind,
        history: relayHistory(run.history),
        input: run.user.text,
        uploadIds: uploadIds
      });
      run.binding = await this.repository.bindRelayJob(run.assistant.id, run.clientTurnId, job);
      if (run.cancelRequested || run.binding.cancelRequested || this.activeRun !== run || !run.acceptingEvents) {
        await this.relay.cancel(job.id);
        return;
      }
      const subscription = await this.relay.replay(job.id, run.binding.lastAppliedSequence, new ActiveRunObserver(this, run));
      run.subscription = subscription;
      if (this.activeRun !== run || !run.acceptingEvents) {
        subscription.close();
      }
    } catch (error) {
      if (error instanceof RelayOperationFailure && !error.error.retryable) {
        await this.finishRun(run, 'failed', error.error, false);
        return;
      }
      // A recoverable create/replay failure never discards the persisted
      // idempotency key. Foreground/network restoration retries the same turn.
      this.acceptRelayConnectionState(run, 'offline');
    }
  }

  private shouldStopBeforeRelayWork(run: ActiveRun): boolean {
    return run.cancelRequested || this.activeRun !== run || !run.acceptingEvents || run.finishing;
  }

  private async cancelRunBeforeBinding(run: ActiveRun): Promise<void> {
    run.cancelRequested = true;
    try {
      run.binding = await this.repository.requestRelayCancellation(run.assistant.id, run.clientTurnId, this.clock.now());
      const relayJobId = run.binding.relayJobId;
      await this.finishRun(run, 'cancelled', undefined, relayJobId !== undefined);
      if (relayJobId !== undefined) {
        void this.cancelRelayJobInBackground(relayJobId);
      }
    } catch (_) {
      // Keep the active Stop surface if cancellation intent could not be made
      // durable. A later explicit Stop/foreground attempt may safely retry it.
      this.acceptRelayConnectionState(run, 'offline');
    }
  }

  /** Local terminal state must not wait for an authenticated relay round trip. */
  private async cancelRelayJobInBackground(relayJobId: string): Promise<void> {
    try {
      await this.relay.cancel(relayJobId);
    } catch (_) {
      // `cancel_requested` is already durable. Cold/foreground recovery will
      // retry against this same job id without reviving the local assistant.
    }
  }

  private async uploadAttachments(attachments: Array<Attachment>): Promise<Array<string>> {
    if (attachments.length === 0) {
      return [];
    }
    const images: Array<RequestImageData> = await this.requireMedia().imageEncoder.encode(attachments);
    const uploadIds: Array<string> = [];
    for (let index = 0; index < images.length; index += 1) {
      const upload = await this.relay.uploadImage(images[index]);
      uploadIds.push(upload.uploadId);
    }
    return uploadIds;
  }

  /** Relay-only entry point; page code subscribes to ChatViewState instead. */
  async acceptRelayEvent(run: ActiveRun, event: RelayEvent): Promise<void> {
    const queued = this.eventTail.then(async (): Promise<void> => {
      if (this.activeRun !== run || !run.acceptingEvents || run.finishing) {
        return;
      }
      const binding = run.binding;
      if (binding === undefined) {
        return;
      }
      const applied = await this.repository.applyRelayEvent(binding, event, this.clock.now());
      run.binding = applied.binding;
      if (applied.outcome === 'duplicate') {
        // A terminal event may have reached the local transaction before an
        // in-memory finalization failure. Replaying it must still release the
        // active UI gate and ACK the relay copy; non-terminal duplicates stay
        // strict no-ops.
        if (applied.terminal) {
          await this.applyEvent(run, responseEventForRelay(event, run.assistant.id));
          if (run.binding.relayJobId !== undefined) {
            await this.acknowledgeTerminalBinding(run.binding);
          }
        }
        return;
      }
      if (applied.outcome === 'gap') {
        this.acceptRelayConnectionState(run, 'recovering');
        if (run.subscription !== undefined) {
          run.subscription.close();
          run.subscription = undefined;
        }
        void this.replayBoundRun(run);
        return;
      }
      if (event.type === 'reasoning_summary_delta' && event.reasoningSummaryDelta !== undefined) {
        run.assistant = withReasoningSummary(run.assistant, event.reasoningSummaryDelta, this.clock.now());
        this.replaceAssistantInState(run.assistant);
      }
      if (event.type === 'tool_activity' && event.activity !== undefined) {
        run.activities = appendOrReplaceActivity(run.activities, event.activity);
        this.replaceMessageActivities(run.assistant.id, run.activities);
      }
      await this.applyEvent(run, responseEventForRelay(event, run.assistant.id));
      if (applied.terminal && run.binding.relayJobId !== undefined) {
        await this.acknowledgeTerminalBinding(run.binding);
      }
    });
    // A rejected application write must reach the finite polling transport.
    // It then keeps its cursor unchanged and retries this exact batch instead
    // of accepting its terminal event and leaving the page stuck on Stop.
    this.eventTail = queued.catch((): void => {});
    try {
      await queued;
    } catch (_) {
      hilog.warn(
        RELAY_LOG_DOMAIN,
        RELAY_LOG_TAG,
        'stage=event_apply_failed seq=%{public}d type=%{public}s',
        event.seq,
        event.type
      );
      // The transport needs a rejection to retain its cursor and retry, but
      // ArkTS must not rethrow an arbitrary platform/RDB object.
      throw new Error('relay event apply failed');
    }
  }

  acceptRelayConnectionState(run: ActiveRun, deliveryState: 'connected' | 'recovering' | 'offline'): void {
    this.eventTail = this.eventTail.then(async (): Promise<void> => {
      if (this.activeRun !== run || !run.acceptingEvents || run.finishing) {
        return;
      }
      this.dispatch(run, { kind: 'deliveryChanged', requestId: run.id, deliveryState: deliveryState });
    }).catch((): void => {});
  }

  private async replayBoundRun(run: ActiveRun): Promise<void> {
    if (run.binding?.relayJobId === undefined || this.activeRun !== run || !run.acceptingEvents) {
      return;
    }
    try {
      const subscription = await this.relay.replay(
        run.binding.relayJobId,
        run.binding.lastAppliedSequence,
        new ActiveRunObserver(this, run)
      );
      run.subscription = subscription;
      if (this.activeRun !== run || !run.acceptingEvents) {
        subscription.close();
      }
    } catch (_) {
      this.acceptRelayConnectionState(run, 'offline');
    }
  }

  /** ACK only after the terminal cursor is committed; retry remains safe after process death. */
  private async acknowledgeTerminalBinding(binding: RelayJobBinding): Promise<void> {
    if (!isTerminalRelayBinding(binding) || binding.relayJobId === undefined) {
      return;
    }
    try {
      await this.relay.acknowledge(binding.relayJobId, binding.lastAppliedSequence);
      await this.repository.markRelayJobAcknowledged(binding, this.clock.now());
    } catch (_) {
      // The durable terminal row/cursor remains eligible for the serialized
      // recovery coordinator; never discard a completed local response.
    }
  }

  private async applyEvent(run: ActiveRun, event: ResponseStreamEvent): Promise<void> {
    switch (event.kind) {
      case 'started':
        return;
      case 'reasoningStarted':
        this.dispatch(run, { kind: 'reasoningStarted', requestId: run.id });
        return;
      case 'generationStarted':
        this.dispatch(run, { kind: 'generationStarted', requestId: run.id });
        return;
      case 'textDelta':
        if (event.delta !== undefined) {
          this.dispatch(run, { kind: 'textDelta', requestId: run.id, delta: event.delta });
          run.text = this.state.request.text;
          run.assistant = withAssistantContent(run.assistant, run.text, 'streaming', run.usage, this.clock.now());
          this.replaceAssistantInState(run.assistant);
          this.checkpoints.update(run.assistant.id, run.ownerId, run.text, run.assistant.updatedAt);
        }
        return;
      case 'searchStarted':
        this.dispatch(run, { kind: 'searchStarted', requestId: run.id });
        this.startSearchActivity(run, event.searchAction, event.query);
        return;
      case 'searchSources':
        if (event.sources !== undefined) {
          this.dispatch(run, { kind: 'searchSources', requestId: run.id, sources: event.sources });
          run.sources = event.sources.slice();
          this.replaceMessageSources(run.assistant.id, run.sources);
          this.completeSearchActivity(run, event.sources.length);
        }
        return;
      case 'usage':
        if (event.usage !== undefined) {
          this.dispatch(run, { kind: 'usageReceived', requestId: run.id, usage: event.usage });
          run.usage = event.usage;
          run.assistant = withAssistantContent(run.assistant, run.text, 'streaming', run.usage, this.clock.now());
          this.replaceAssistantInState(run.assistant);
        }
        return;
      case 'completed':
        await this.finishRun(run, 'completed', undefined, true);
        return;
      case 'cancelled':
        await this.finishRun(run, 'cancelled', undefined, true);
        return;
      case 'failed':
        if (event.error !== undefined && event.error.kind === 'interrupted') {
          await this.finishRun(run, 'interrupted', event.error, true);
        } else {
          const error = event.error === undefined
            ? appError('unknown', 'The response could not be completed.', true, 'stream_failed')
            : event.error;
          if (this.shouldRetryWithoutSearch(run, error)) {
            await this.retryWithoutSearch(run);
            return;
          }
          await this.finishRun(run, 'failed', error, true);
        }
        return;
      default:
        return;
    }
  }

  private dispatch(run: ActiveRun, action: RequestAction): void {
    if (this.activeRun !== run || !run.acceptingEvents) {
      return;
    }
    this.state = {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: reduceRequestState(this.state.request, action),
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(false);
  }

  /**
   * A local configuration/media/persistence failure occurs before a turn is
   * committed and before any network request exists. Still publish a typed
   * failed request so the composer can retain its draft and show recovery copy.
   */
  private failPreNetwork(error: Object): void {
    const requestId = this.ids.next();
    const prepared = reduceRequestState(initialRequestState(), { kind: 'start', requestId: requestId });
    this.state = {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: reduceRequestState(prepared, {
        kind: 'failed', requestId: requestId, error: preNetworkError(error)
      }),
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(true);
  }

  private startSearchActivity(run: ActiveRun, action?: SearchAction, query?: string): void {
    if (run.activities.length === 0) {
      run.activities.push({
        id: this.ids.next(),
        messageId: run.assistant.id,
        kind: 'webSearch',
        displayText: '正在搜索网络',
        status: 'started',
        createdAt: this.clock.now()
      });
    }
    if (action !== undefined && action !== 'search' && run.activities.length > 0) {
      const activity = run.activities[0];
      run.activities[0] = {
        id: activity.id,
        messageId: activity.messageId,
        kind: activity.kind,
        displayText: searchActionSummary(action),
        status: 'started',
        createdAt: activity.createdAt
      };
    }
    if (query !== undefined && query.length > 0 && run.activities.length > 0) {
      const activity = run.activities[0];
      run.activities[0] = {
        id: activity.id,
        messageId: activity.messageId,
        kind: activity.kind,
        displayText: searchActionSummary(action === undefined ? 'search' : action) + '：' + query,
        status: 'started',
        createdAt: activity.createdAt
      };
    }
  }

  private completeSearchActivity(run: ActiveRun, sourceCount: number): void {
    this.startSearchActivity(run);
    const activity = run.activities[0];
    run.activities[0] = {
      id: activity.id,
      messageId: activity.messageId,
      kind: activity.kind,
      displayText: sourceCount > 0 ? '已找到 ' + sourceCount.toString() + ' 个来源' : '已完成网络搜索',
      status: 'completed',
      createdAt: activity.createdAt
    };
  }

  private markSearchUnavailable(run: ActiveRun): void {
    if (run.activities.length === 0) {
      run.activities.push({
        id: this.ids.next(),
        messageId: run.assistant.id,
        kind: 'webSearch',
        displayText: '联网搜索暂不可用，本次回答未使用联网信息',
        status: 'failed',
        createdAt: this.clock.now()
      });
      return;
    }
    const activity = run.activities[0];
    run.activities[0] = {
      id: activity.id,
      messageId: activity.messageId,
      kind: activity.kind,
      displayText: '联网搜索暂不可用，本次回答未使用联网信息',
      status: 'failed',
      createdAt: activity.createdAt
    };
  }

  private shouldRetryWithoutSearch(run: ActiveRun, error: AppError): boolean {
    // The relay worker owns provider compatibility and never asks the client
    // to start a second upstream request after a visible event.
    return false;
  }

  private async retryWithoutSearch(run: ActiveRun): Promise<void> {
    await this.finishRun(
      run,
      'failed',
      appError('invalidRequest', 'The relay rejected this request.', false, 'relay_search_unsupported'),
      false
    );
  }

  private webSearchEnabledFor(kind: ModelKind): boolean {
    return !this.searchUnavailableModels.has(kind);
  }

  private async finishRun(
    run: ActiveRun,
    status: 'completed' | 'failed' | 'cancelled' | 'interrupted',
    error: AppError | undefined,
    flushCheckpoint: boolean
  ): Promise<void> {
    if (run.finishing) {
      return;
    }
    // A queued streaming publish would otherwise expose terminal/idle state
    // while the repository still contains the streaming placeholder.
    if (this.pendingUiUpdate !== undefined) {
      this.pendingUiUpdate.cancel();
      this.pendingUiUpdate = undefined;
    }
    const terminalRequest = reduceRequestState(this.state.request, terminalAction(run.id, status, error));
    run.finishing = true;
    run.acceptingEvents = false;
    if (run.subscription !== undefined) {
      run.subscription.close();
    }
    if (flushCheckpoint) {
      try {
        await this.checkpoints.flush(run.assistant.id, run.ownerId, run.text, this.clock.now());
      } catch (_) {
        // The guarded final write below still records a terminal outcome.
      }
    } else {
      this.checkpoints.cancel(run.assistant.id);
    }
    if (status === 'completed' && run.webSearchEnabled && run.activities.length > 0) {
      this.completeSearchActivity(run, run.sources.length);
    }
    const terminalAssistant = withAssistantContent(run.assistant, run.text, status, run.usage, this.clock.now());
    try {
      await this.repository.finalizeAssistant(terminalAssistant, run.sources, run.activities, run.ownerId);
      run.assistant = terminalAssistant;
      this.state = {
        session: this.state.session,
        messages: replaceMessage(this.state.messages, terminalAssistant),
        request: terminalRequest,
        messageAttachments: this.state.messageAttachments.slice(),
        messageSources: this.state.messageSources.slice(),
        messageActivities: this.state.messageActivities.slice(),
        selection: this.state.selection,
        availableModelKinds: this.state.availableModelKinds.slice(),
        contextTruncated: this.state.contextTruncated
      };
    } catch (_) {
      // Do not publish a completed in-memory row while RDB still owns a
      // streaming placeholder. Convert any surviving stream rows to the
      // durable interrupted state so reopening the session cannot hide the
      // answer until the user switches away and back again.
      try {
        await this.repository.recoverInterruptedStreams();
      } catch (_) {}
      const persistenceError = appError(
        'storageFailure', 'The completed answer could not be saved locally.', true, 'terminal_persistence'
      );
      run.assistant = withAssistantContent(terminalAssistant, run.text, 'interrupted', run.usage, this.clock.now());
      this.state = {
        session: this.state.session,
        messages: replaceMessage(this.state.messages, run.assistant),
        request: reduceRequestState(this.state.request, terminalAction(run.id, 'interrupted', persistenceError)),
        messageAttachments: this.state.messageAttachments.slice(),
        messageSources: this.state.messageSources.slice(),
        messageActivities: this.state.messageActivities.slice(),
        selection: this.state.selection,
        availableModelKinds: this.state.availableModelKinds.slice(),
        contextTruncated: this.state.contextTruncated
      };
    } finally {
      // Keep the active-run gate until terminal persistence settles. Otherwise
      // an immediate send/session reload can read the still-streaming row and
      // overwrite the completed in-memory answer until the user reopens it.
      if (this.activeRun === run) {
        this.activeRun = undefined;
      }
      this.publish(true);
    }
  }

  private invalidateRun(run: ActiveRun): void {
    run.acceptingEvents = false;
    run.finishing = true;
    if (this.activeRun === run) {
      this.activeRun = undefined;
    }
    if (run.subscription !== undefined) {
      run.subscription.close();
    }
    this.checkpoints.cancel(run.assistant.id);
  }

  private replaceAssistantInState(assistant: ChatMessage): void {
    this.state = {
      session: this.state.session,
      messages: replaceMessage(this.state.messages, assistant),
      request: this.state.request,
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(false);
  }

  private publish(immediate: boolean): void {
    if (immediate) {
      if (this.pendingUiUpdate !== undefined) {
        this.pendingUiUpdate.cancel();
        this.pendingUiUpdate = undefined;
      }
      this.notifySubscribers();
      return;
    }
    if (this.pendingUiUpdate !== undefined) {
      return;
    }
    this.pendingUiUpdate = this.uiScheduler.schedule(CHAT_UI_UPDATE_DELAY_MS, (): void => {
      this.pendingUiUpdate = undefined;
      this.notifySubscribers();
    });
  }

  private notifySubscribers(): void {
    const snapshot = this.snapshot();
    for (const listener of this.subscribers.values()) {
      try {
        listener(snapshot);
      } catch (_) {}
    }
  }

  private snapshot(): ChatViewState {
    return {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: {
        phase: this.state.request.phase,
        requestId: this.state.request.requestId,
        retryOf: this.state.request.retryOf,
        text: this.state.request.text,
        sources: this.state.request.sources.slice(),
        searchUnavailable: this.state.request.searchUnavailable,
        usage: this.state.request.usage,
        error: this.state.request.error
      },
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
  }

  private async enqueueCommand<T>(operation: () => Promise<T>): Promise<T> {
    let resolveResult: (value: T) => void = () => {};
    let rejectResult: (reason?: Object) => void = () => {};
    const result = new Promise<T>((resolve: (value: T) => void, reject: (reason?: Object) => void): void => {
      resolveResult = resolve;
      rejectResult = reject;
    });
    this.commandTail = this.commandTail.then(async (): Promise<void> => {
      try {
        resolveResult(await operation());
      } catch (error) {
        rejectResult(error);
      }
    }).catch((): void => {});
    return await result;
  }

  private currentFailureFor(message: ChatMessage): AppError | undefined {
    if (message.status !== 'failed' || this.state.request.phase !== 'failed') {
      return undefined;
    }
    for (let index = this.state.messages.length - 1; index >= 0; index -= 1) {
      if (this.state.messages[index].role === 'assistant') {
        return this.state.messages[index].id === message.id ? this.state.request.error : undefined;
      }
    }
    return undefined;
  }

  private hasActiveRequest(): boolean {
    return this.activeRun !== undefined || this.pendingSend !== undefined;
  }

  private clearCancelledPendingSend(pending: PendingSend): void {
    if (this.pendingSend !== pending) {
      return;
    }
    this.pendingSend = undefined;
    this.state = {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: initialRequestState(),
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(true);
  }

  private hasDraftAttachments(): boolean {
    return this.media !== undefined && this.media.draft.list().length > 0;
  }

  private async ensureComposerDraft(): Promise<boolean> {
    if (this.media === undefined) {
      return false;
    }
    const sessionId = this.state.session?.id ?? this.draftSessionId ?? this.ids.next();
    if (this.draftSessionId === sessionId) {
      return true;
    }
    await this.discardComposerDraft();
    await this.media.draft.begin(sessionId);
    this.draftSessionId = sessionId;
    return true;
  }

  private async discardComposerDraft(): Promise<void> {
    if (this.media === undefined) {
      this.draftSessionId = undefined;
      return;
    }
    try {
      await this.media.draft.discard();
    } finally {
      this.draftSessionId = undefined;
    }
  }

  private requireMedia(): ChatMediaComposer {
    if (this.media === undefined) {
      throw new Error('media composer is unavailable');
    }
    return this.media;
  }

  private replaceMessageSources(messageId: string, sources: Array<SearchSource>): void {
    this.state = {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: this.state.request,
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: sourcesForMessageReplacement(this.state.messageSources, messageId, sources),
      messageActivities: this.state.messageActivities.slice(),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(false);
  }

  /** The relay reducer is the sole owner of tool-event replay; this only projects its typed result. */
  private replaceMessageActivities(messageId: string, activities: Array<ToolActivity>): void {
    this.state = {
      session: this.state.session,
      messages: this.state.messages.slice(),
      request: this.state.request,
      messageAttachments: this.state.messageAttachments.slice(),
      messageSources: this.state.messageSources.slice(),
      messageActivities: activitiesForMessageReplacement(this.state.messageActivities, messageId, activities),
      selection: this.state.selection,
      availableModelKinds: this.state.availableModelKinds.slice(),
      contextTruncated: this.state.contextTruncated
    };
    this.publish(false);
  }

  private async loadMessageAttachments(messages: Array<ChatMessage>): Promise<Array<Attachment>> {
    const result: Array<Attachment> = [];
    for (let index = 0; index < messages.length; index += 1) {
      if (messages[index].role !== 'user') {
        continue;
      }
      const attachments = await this.repository.listAttachments(messages[index].id);
      for (let attachmentIndex = 0; attachmentIndex < attachments.length; attachmentIndex += 1) {
        result.push(attachments[attachmentIndex]);
      }
    }
    return result;
  }
}

function emptyViewState(): ChatViewState {
  return { messages: [], request: initialRequestState(), messageAttachments: [], messageSources: [], messageActivities: [], availableModelKinds: [], contextTruncated: false };
}

function preNetworkError(error: Object): AppError {
  if (error instanceof MediaFailure) {
    return appError('storageFailure', 'The local image could not be prepared.', true, 'preflight_media');
  }
  if (error instanceof ConfigurationFailure || error instanceof PreferencesFailure) {
    return appError('storageFailure', 'Local configuration is unavailable.', true, 'preflight_configuration');
  }
  if (error instanceof PersistenceFailure) {
    return appError('storageFailure', 'Local chat data is unavailable.', true, 'preflight_storage');
  }
  return appError('storageFailure', 'Local chat data could not be saved.', true, 'preflight_storage');
}

function selectionFor(settings: ChatRuntimeSettings, kind: ModelKind, effort: ReasoningEffort | undefined): ModelSelection | undefined {
  const selectedEffort = effort === undefined
    ? (kind === 'terra' ? settings.terraEffort : kind === 'sol' ? settings.solEffort : settings.grokEffort)
    : effort;
  return resolveModelSelection(settings.profiles, kind, selectedEffort);
}

/** Uses the first configured profile only when a persisted selection no longer exists. */
function fallbackSelectionFor(settings: ChatRuntimeSettings, kind: ModelKind, effort: ReasoningEffort | undefined): ModelSelection | undefined {
  const selected = selectionFor(settings, kind, effort);
  if (selected !== undefined || settings.profiles.length === 0) {
    return selected;
  }
  return selectionFor(settings, settings.profiles[0].kind, effort);
}

function modelKindsFor(settings: ChatRuntimeSettings): Array<ModelKind> {
  const kinds: Array<ModelKind> = [];
  for (let index = 0; index < settings.profiles.length; index += 1) {
    kinds.push(settings.profiles[index].kind);
  }
  return kinds;
}

function newSession(id: string, text: string, modelKind: ModelKind, now: number): ChatSession {
  return { id: id, title: deriveSessionTitle(text), modelKind: modelKind, createdAt: now, updatedAt: now };
}

function touchSession(session: ChatSession, modelKind: ModelKind, now: number): ChatSession {
  return { id: session.id, title: session.title, modelKind: modelKind, createdAt: session.createdAt, updatedAt: now };
}

function userMessage(id: string, sessionId: string, text: string, now: number): ChatMessage {
  return { id: id, sessionId: sessionId, role: 'user', text: text, status: 'completed', createdAt: now, updatedAt: now };
}

function streamingAssistant(id: string, sessionId: string, selection: ModelSelection, now: number): ChatMessage {
  return {
    id: id,
    sessionId: sessionId,
    role: 'assistant',
    text: '',
    status: 'streaming',
    modelKind: selection.profile.kind,
    modelId: selection.profile.modelId,
    reasoningEffort: selection.effort,
    createdAt: now,
    updatedAt: now
  };
}

function searchActionSummary(action: SearchAction): string {
  if (action === 'openPage') {
    return '正在打开搜索来源';
  }
  if (action === 'findPage') {
    return '正在查找页面内容';
  }
  return '正在搜索网络';
}

function makeRun(
  id: string,
  clientTurnId: string,
  session: ChatSession,
  user: ChatMessage,
  assistant: ChatMessage,
  selection: ModelSelection,
  history: Array<ChatMessage>,
  attachments: Array<Attachment>,
  webSearchEnabled: boolean
): ActiveRun {
  return {
    id: id,
    ownerId: clientTurnId,
    clientTurnId: clientTurnId,
    session: session,
    user: user,
    assistant: assistant,
    selection: selection,
    history: history,
    attachments: attachments.slice(),
    text: '',
    sources: [],
    activities: [],
    webSearchEnabled: webSearchEnabled,
    searchFallbackUsed: false,
    acceptingEvents: true,
    finishing: false,
    cancelRequested: false
  };
}

function messageIds(messages: Array<ChatMessage>): Array<string> {
  const result: Array<string> = [];
  for (let index = 0; index < messages.length; index += 1) {
    result.push(messages[index].id);
  }
  return result;
}

function withoutSourcesForMessage(sources: Array<SearchSource>, messageId: string): Array<SearchSource> {
  return sourcesForMessageReplacement(sources, messageId, []);
}

function withoutActivitiesForMessage(activities: Array<ToolActivity>, messageId: string): Array<ToolActivity> {
  return activitiesForMessageReplacement(activities, messageId, []);
}

function sourcesForMessageReplacement(
  existing: Array<SearchSource>,
  messageId: string,
  replacement: Array<SearchSource>
): Array<SearchSource> {
  const result: Array<SearchSource> = [];
  for (let index = 0; index < existing.length; index += 1) {
    if (existing[index].messageId !== messageId) {
      result.push(existing[index]);
    }
  }
  for (let index = 0; index < replacement.length; index += 1) {
    if (replacement[index].messageId === messageId) {
      result.push(replacement[index]);
    }
  }
  return result;
}

/** Keeps the persisted relay event order while replacing one assistant's typed activity projection. */
function activitiesForMessageReplacement(
  existing: Array<ToolActivity>,
  messageId: string,
  replacement: Array<ToolActivity>
): Array<ToolActivity> {
  const result: Array<ToolActivity> = [];
  for (let index = 0; index < existing.length; index += 1) {
    if (existing[index].messageId !== messageId) {
      result.push(existing[index]);
    }
  }
  for (let index = 0; index < replacement.length; index += 1) {
    if (replacement[index].messageId === messageId) {
      result.push(replacement[index]);
    }
  }
  return result;
}

/** Relay activity ids are stable per normalized event; retain prior stages for the completed timeline. */
function appendOrReplaceActivity(activities: Array<ToolActivity>, next: ToolActivity): Array<ToolActivity> {
  const result: Array<ToolActivity> = [];
  let replaced = false;
  for (let index = 0; index < activities.length; index += 1) {
    if (activities[index].id === next.id) {
      result.push(next);
      replaced = true;
    } else {
      result.push(activities[index]);
    }
  }
  // A searching phase can arrive before its structured tool event. Upgrade
  // that generic started row in place so the live timeline has one start
  // stage, while later completion remains a separate durable stage.
  if (!replaced && next.status === 'started') {
    for (let index = 0; index < result.length; index += 1) {
      if (result[index].kind === next.kind && result[index].status === 'started') {
        result[index] = next;
        replaced = true;
        break;
      }
    }
  }
  if (!replaced) {
    result.push(next);
  }
  return result;
}

function withAssistantContent(
  assistant: ChatMessage,
  text: string,
  status: 'streaming' | 'completed' | 'failed' | 'cancelled' | 'interrupted',
  usage: TokenUsage | undefined,
  updatedAt: number
): ChatMessage {
  return {
    id: assistant.id,
    sessionId: assistant.sessionId,
    role: 'assistant',
    text: text,
    status: status,
    modelKind: assistant.modelKind,
    modelId: assistant.modelId,
    reasoningEffort: assistant.reasoningEffort,
    reasoningSummary: assistant.reasoningSummary,
    inputTokens: usage?.inputTokens,
    outputTokens: usage?.outputTokens,
    totalTokens: usage?.totalTokens,
    createdAt: assistant.createdAt,
    updatedAt: updatedAt
  };
}

class RecoveryRelayObserver implements RelayEventObserver {
  private readonly orchestrator: ChatOrchestrator;
  private readonly binding: RelayJobBinding;

  constructor(orchestrator: ChatOrchestrator, binding: RelayJobBinding) {
    this.orchestrator = orchestrator;
    this.binding = binding;
  }

  onEvent(event: RelayEvent): Promise<void> {
    return this.orchestrator.acceptRecoveredRelayEvent(this.binding, event);
  }

  onConnectionState(_state: 'connected' | 'recovering' | 'offline'): void {}
}

function withReasoningSummary(assistant: ChatMessage, delta: string, updatedAt: number): ChatMessage {
  const current = assistant.reasoningSummary === undefined ? '' : assistant.reasoningSummary;
  const summary = (current + delta).substring(0, 4096);
  return {
    id: assistant.id,
    sessionId: assistant.sessionId,
    role: assistant.role,
    text: assistant.text,
    status: assistant.status,
    modelKind: assistant.modelKind,
    modelId: assistant.modelId,
    reasoningEffort: assistant.reasoningEffort,
    reasoningSummary: summary,
    inputTokens: assistant.inputTokens,
    outputTokens: assistant.outputTokens,
    totalTokens: assistant.totalTokens,
    createdAt: assistant.createdAt,
    updatedAt: updatedAt
  };
}

function responseEventForRelay(event: RelayEvent, messageId: string): ResponseStreamEvent {
  if (event.type === 'phase') {
    if (event.phase === 'preparing') {
      return { kind: 'started' };
    }
    if (event.phase === 'reasoning') {
      return { kind: 'reasoningStarted' };
    }
    if (event.phase === 'searching') {
      return { kind: 'searchStarted' };
    }
    return { kind: 'generationStarted' };
  }
  if (event.type === 'text_delta') {
    return { kind: 'textDelta', delta: event.textDelta };
  }
  if (event.type === 'sources') {
    const sources: Array<SearchSource> = [];
    for (let index = 0; index < (event.sources?.length ?? 0); index += 1) {
      const source = event.sources![index];
      sources.push({
        id: source.id,
        messageId: messageId,
        title: source.title,
        url: source.url,
        domain: source.domain,
        citationStart: source.citationStart,
        citationEnd: source.citationEnd
      });
    }
    return { kind: 'searchSources', sources: sources };
  }
  if (event.type === 'terminal') {
    if (event.terminalStatus === 'completed') {
      return { kind: 'completed' };
    }
    if (event.terminalStatus === 'cancelled') {
      return { kind: 'cancelled' };
    }
    return { kind: 'failed', error: event.error };
  }
  return { kind: 'started' };
}

function relayHistory(messages: Array<ChatMessage>): Array<RelayHistoryTurn> {
  const result: Array<RelayHistoryTurn> = [];
  for (let index = 0; index < messages.length; index += 1) {
    const message = messages[index];
    if (message.status !== 'completed' || (message.role !== 'user' && message.role !== 'assistant')) {
      continue;
    }
    result.push({ role: message.role, text: message.text });
  }
  return result;
}

function relayRevision(selection: ModelSelection): number {
  return selection.profile.relayProfileRevision === undefined ? 1 : selection.profile.relayProfileRevision;
}

function isTerminalRelayBinding(binding: RelayJobBinding): boolean {
  return binding.state === 'completed' || binding.state === 'failed' || binding.state === 'cancelled';
}

function replaceMessage(messages: Array<ChatMessage>, replacement: ChatMessage): Array<ChatMessage> {
  const result: Array<ChatMessage> = [];
  for (let index = 0; index < messages.length; index += 1) {
    result.push(messages[index].id === replacement.id ? replacement : messages[index]);
  }
  return result;
}

function findAssistantIndex(messages: Array<ChatMessage>, id: string): number {
  for (let index = 0; index < messages.length; index += 1) {
    if (messages[index].id === id && messages[index].role === 'assistant') {
      return index;
    }
  }
  return -1;
}

function previousUserFor(messages: Array<ChatMessage>, assistantIndex: number, sessionId: string): ChatMessage | undefined {
  for (let index = assistantIndex - 1; index >= 0; index -= 1) {
    const candidate = messages[index];
    if (candidate.sessionId === sessionId && candidate.role === 'user' && candidate.status === 'completed') {
      return candidate;
    }
  }
  return undefined;
}

function canRestartMessage(message: ChatMessage, currentError?: AppError): boolean {
  if (message.status === 'failed') {
    return currentError !== undefined && currentError.retryable;
  }
  return message.status === 'cancelled' || message.status === 'interrupted' || message.status === 'completed';
}

function normalizeSessionTitle(value: string): string | undefined {
  const title = value.trim();
  if (title.length === 0 || title.length > 80) {
    return undefined;
  }
  for (let index = 0; index < title.length; index += 1) {
    const code = title.charCodeAt(index);
    if (code <= 0x1f || code === 0x7f) {
      return undefined;
    }
  }
  return title;
}

function excludingTurn(messages: Array<ChatMessage>, userId: string, assistantId: string): Array<ChatMessage> {
  const result: Array<ChatMessage> = [];
  for (let index = 0; index < messages.length; index += 1) {
    const message = messages[index];
    if (message.id !== userId && message.id !== assistantId) {
      result.push(message);
    }
  }
  return result;
}

function terminalAction(
  requestId: string,
  status: 'completed' | 'failed' | 'cancelled' | 'interrupted',
  error: AppError | undefined
): RequestAction {
  if (status === 'completed') {
    return { kind: 'completed', requestId: requestId };
  }
  if (status === 'cancelled') {
    return { kind: 'cancelled', requestId: requestId };
  }
  if (status === 'interrupted') {
    return { kind: 'interrupted', requestId: requestId, error: error };
  }
  return {
    kind: 'failed',
    requestId: requestId,
    error: error === undefined ? appError('unknown', 'The response could not be completed.', true, 'stream_failed') : error
  };
}
