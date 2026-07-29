import {
  ChatIdGenerator,
  ChatOrchestrator,
  ChatClock,
  ChatUiScheduler,
  ScheduledChatUiUpdate
} from '../../../main/ets/application/chat/ChatOrchestrator';
import { appError } from '../../../main/ets/domain/common/AppError';
import { MediaFailure } from '../../../main/ets/domain/media/MediaPolicies';
import { PreferencesFailure } from '../../../main/ets/infrastructure/preferences/PreferencePolicy';
import {
  Attachment,
  ChatMessage,
  ChatSession,
  MessageStatus,
  NormalizedImage,
  ResponseStreamEvent,
  SearchSource,
  ToolActivity
} from '../../../main/ets/domain/chat/ChatEntities';
import { ModelKind, ModelProfile, ModelSelection, ReasoningEffort, SOL_MODEL_PROFILE, TERRA_MODEL_PROFILE } from '../../../main/ets/domain/model/ModelProfile';
import {
  ChatRepositoryPort,
  AttachmentRequestImagePort,
  RequestImageData,
  ChatRequestContract,
  ChatRuntimeSettings,
  ChatRuntimeSettingsPort,
  RequestCancellation,
  RelayChatPort
} from '../../../main/ets/domain/ports/ChatPorts';
import { RelayEvent, RelayEventApplyResult, RelayEventObserver, RelayJobBinding, RelayJobCreateInput, RelayJobDescriptor, RelayOperationFailure, RelaySubmissionCandidate, RelaySubscription, RelayUpload } from '../../../main/ets/domain/relay/RelayContracts';
import { AssistantDraftWriter, DraftCheckpointController, DraftCheckpointScheduler, ScheduledDraftTask } from '../../../main/ets/infrastructure/persistence/DraftCheckpointController';
import { ComposerAttachmentDraftPort, FinalizedAttachmentDraft } from '../../../main/ets/application/media/AttachmentDraftService';
import { MediaAcquisitionResult } from '../../../main/ets/application/media/MediaAcquisitionService';

class TestClock implements ChatClock {
  private value = 100;

  now(): number {
    this.value += 1;
    return this.value;
  }

}

class TestIds implements ChatIdGenerator {
  private nextValue = 1;

  next(): string {
    const value = 'id-' + this.nextValue.toString();
    this.nextValue += 1;
    return value;
  }
}

class TestScheduledTask implements ScheduledChatUiUpdate, ScheduledDraftTask {
  private readonly task: () => void;
  cancelled = false;

  constructor(task: () => void) {
    this.task = task;
  }

  cancel(): void {
    this.cancelled = true;
  }

  fire(): void {
    if (!this.cancelled) {
      this.task();
    }
  }
}

class TestScheduler implements ChatUiScheduler, DraftCheckpointScheduler {
  readonly delays: Array<number> = [];
  readonly tasks: Array<TestScheduledTask> = [];

  schedule(delayMs: number, task: () => void): TestScheduledTask {
    this.delays.push(delayMs);
    const scheduled = new TestScheduledTask(task);
    this.tasks.push(scheduled);
    return scheduled;
  }

  fireAll(): void {
    for (let index = 0; index < this.tasks.length; index += 1) {
      this.tasks[index].fire();
    }
  }
}

class TestCancellation implements RequestCancellation, RelaySubscription {
  cancelled = false;

  cancel(): void {
    this.cancelled = true;
  }

  close(): void { this.cancel(); }
}

class FakeNetwork implements RelayChatPort {
  readonly requests: Array<ChatRequestContract> = [];
  readonly jobs: Array<RelayJobCreateInput> = [];
  uploadCount = 0;
  replayCount = 0;
  private observer: RelayEventObserver | undefined = undefined;
  readonly cancellation: TestCancellation = new TestCancellation();
  private nextSequence = 1;
  failCreate = false;
  createFailure: RelayOperationFailure | undefined = undefined;
  failAcknowledgement = false;
  cancelCount = 0;
  private createGate: Promise<void> = Promise.resolve();
  private releaseCreate: (() => void) | undefined = undefined;
  private cancelGate: Promise<void> = Promise.resolve();
  private releaseCancel: (() => void) | undefined = undefined;

  blockCreate(): void {
    this.createGate = new Promise<void>((resolve: () => void): void => { this.releaseCreate = resolve; });
  }

  unblockCreate(): void {
    if (this.releaseCreate !== undefined) {
      this.releaseCreate();
      this.releaseCreate = undefined;
    }
  }

  blockCancel(): void {
    this.cancelGate = new Promise<void>((resolve: () => void): void => { this.releaseCancel = resolve; });
  }

  unblockCancel(): void {
    if (this.releaseCancel !== undefined) {
      this.releaseCancel();
      this.releaseCancel = undefined;
    }
  }
  readonly acknowledgements: Array<string> = [];

  async uploadImage(_image: RequestImageData): Promise<RelayUpload> {
    this.uploadCount += 1;
    return { uploadId: 'upload-' + this.uploadCount.toString(), expiresAt: 1 };
  }
  async createJob(input: RelayJobCreateInput): Promise<RelayJobDescriptor> {
    this.jobs.push(input);
    if (this.createFailure !== undefined) {
      throw this.createFailure;
    }
    if (this.failCreate) {
      throw new Error('fixture-only relay create failure');
    }
    const current: ChatMessage = { id: input.clientTurnId + '-user', sessionId: 'fixture-session', role: 'user', text: input.input, status: 'completed', createdAt: 1, updatedAt: 1 };
    this.requests.push({
      baseUrl: 'https://relay.invalid', selection: { profile: copyProfile(TERRA_MODEL_PROFILE), effort: 'medium' }, history: [],
      currentMessage: current, currentImages: [], assistantMessageId: input.clientTurnId + '-assistant', webSearchEnabled: true
    });
    await this.createGate;
    return { id: 'job-' + input.clientTurnId, state: 'queued', lastSequence: 0, profileRevision: 1 };
  }
  async getJob(_jobId: string): Promise<RelayJobDescriptor> { return { id: 'job', state: 'queued', lastSequence: 0, profileRevision: 1 }; }
  async replay(_jobId: string, _afterSequence: number, observer: RelayEventObserver): Promise<RelaySubscription> {
    this.replayCount += 1;
    this.observer = observer;
    return this.cancellation;
  }
  async acknowledge(jobId: string, lastSequence: number): Promise<void> {
    this.acknowledgements.push(jobId + ':' + lastSequence.toString());
    if (this.failAcknowledgement) {
      throw new Error('fixture-only acknowledgement failure');
    }
  }
  async cancel(_jobId: string): Promise<RelayJobDescriptor> {
    this.cancelCount += 1;
    await this.cancelGate;
    this.cancellation.cancel();
    return { id: 'job', state: 'cancelled', lastSequence: this.nextSequence, profileRevision: 1, terminalStatus: 'cancelled' };
  }

  emit(event: ResponseStreamEvent): void {
    if (this.observer === undefined) { return; }
    void this.observer.onEvent(relayEventFor(event, this.nextSequence)).catch((): void => {});
    this.nextSequence += 1;
  }

  emitRelay(event: RelayEvent): void {
    if (this.observer !== undefined) { void this.observer.onEvent(event).catch((): void => {}); }
  }
}

class FakeSettings implements ChatRuntimeSettingsPort {
  readonly saved: Array<ModelSelection> = [];
  private readonly settings: ChatRuntimeSettings;
  failLoad = false;
  loadCount = 0;

  constructor() {
    this.settings = {
      baseUrl: 'https://example.com/v1',
      profiles: [copyProfile(TERRA_MODEL_PROFILE), copyProfile(SOL_MODEL_PROFILE)],
      lastModelKind: 'terra',
      terraEffort: 'medium',
      solEffort: 'medium',
      grokEffort: 'medium'
    };
  }

  async load(): Promise<ChatRuntimeSettings> {
    this.loadCount += 1;
    if (this.failLoad) {
      throw new PreferencesFailure('storage_failure');
    }
    return {
      baseUrl: this.settings.baseUrl,
      profiles: this.settings.profiles.map((profile: ModelProfile): ModelProfile => copyProfile(profile)),
      lastModelKind: this.settings.lastModelKind,
      terraEffort: this.settings.terraEffort,
      solEffort: this.settings.solEffort,
      grokEffort: this.settings.grokEffort
    };
  }

  async saveSelection(selection: ModelSelection): Promise<void> {
    this.saved.push(selection);
    this.settings.lastModelKind = selection.profile.kind;
    if (selection.profile.kind === 'terra') {
      this.settings.terraEffort = selection.effort;
    } else {
      this.settings.solEffort = selection.effort;
    }
  }

  setConfiguredModels(kinds: Array<ModelKind>): void {
    const profiles: Array<ModelProfile> = [];
    for (let index = 0; index < kinds.length; index += 1) {
      profiles.push(copyProfile(kinds[index] === 'terra' ? TERRA_MODEL_PROFILE : SOL_MODEL_PROFILE));
    }
    this.settings.profiles = profiles;
  }
}

class FakeAttachmentDraft implements ComposerAttachmentDraftPort {
  private sessionId: string | undefined = undefined;
  private attachments: Array<NormalizedImage> = [];
  failFinalize = false;

  async begin(sessionId: string): Promise<void> {
    this.sessionId = sessionId;
    this.attachments = [];
  }

  list(): Array<NormalizedImage> {
    return this.attachments.slice();
  }

  async addPhotos(): Promise<MediaAcquisitionResult> {
    const image = draftImage('draft-photo', 'photo', this.requireSession());
    this.attachments.push(image);
    return { kind: 'added', attachments: [image] };
  }

  async addCameraPhoto(): Promise<MediaAcquisitionResult> {
    const image = draftImage('draft-camera', 'camera', this.requireSession());
    this.attachments.push(image);
    return { kind: 'added', attachments: [image] };
  }

  async remove(attachmentId: string): Promise<boolean> {
    for (let index = 0; index < this.attachments.length; index += 1) {
      if (this.attachments[index].id === attachmentId) {
        this.attachments.splice(index, 1);
        return true;
      }
    }
    return false;
  }

  async discard(): Promise<void> {
    this.sessionId = undefined;
    this.attachments = [];
  }

  finalize(messageId: string): FinalizedAttachmentDraft {
    if (this.failFinalize) {
      throw new MediaFailure('image_invalid');
    }
    const sessionId = this.sessionId;
    if (sessionId === undefined) {
      throw new Error('missing draft session');
    }
    const result: Array<Attachment> = [];
    for (let index = 0; index < this.attachments.length; index += 1) {
      const image = this.attachments[index];
      result.push({
        id: image.id,
        messageId: messageId,
        origin: image.origin,
        mimeType: image.mimeType,
        normalizedPath: image.normalizedPath,
        thumbnailPath: image.thumbnailPath,
        width: image.width,
        height: image.height,
        byteSize: image.byteSize,
        createdAt: image.createdAt
      });
    }
    this.sessionId = undefined;
    this.attachments = [];
    return { sessionId: sessionId, attachments: result };
  }

  async restore(finalized: FinalizedAttachmentDraft): Promise<void> {
    this.sessionId = finalized.sessionId;
    this.attachments = finalized.attachments.map((attachment: Attachment): NormalizedImage => ({
      id: attachment.id,
      origin: attachment.origin,
      mimeType: attachment.mimeType,
      normalizedPath: attachment.normalizedPath,
      thumbnailPath: attachment.thumbnailPath,
      width: attachment.width,
      height: attachment.height,
      byteSize: attachment.byteSize,
      createdAt: attachment.createdAt
    }));
  }

  private requireSession(): string {
    if (this.sessionId === undefined) {
      throw new Error('missing draft session');
    }
    return this.sessionId;
  }
}

class FakeAttachmentEncoder implements AttachmentRequestImagePort {
  readonly calls: Array<Array<Attachment>> = [];

  async encode(attachments: Array<Attachment>): Promise<Array<RequestImageData>> {
    this.calls.push(attachments.slice());
    const result: Array<RequestImageData> = [];
    for (let index = 0; index < attachments.length; index += 1) {
      result.push({ dataUrl: 'data:image/jpeg;base64,AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' });
    }
    return result;
  }
}

class FakeRepository implements ChatRepositoryPort, AssistantDraftWriter {
  readonly sessions: Map<string, ChatSession> = new Map<string, ChatSession>();
  readonly messages: Map<string, Array<ChatMessage>> = new Map<string, Array<ChatMessage>>();
  readonly attachments: Map<string, Array<Attachment>> = new Map<string, Array<Attachment>>();
  readonly sources: Array<SearchSource> = [];
  readonly activities: Array<ToolActivity> = [];
  readonly relayCandidates: Map<string, RelaySubmissionCandidate> = new Map<string, RelaySubmissionCandidate>();
  readonly acknowledgedRelayJobs: Set<string> = new Set<string>();
  readonly events: Array<string> = [];
  finalizedSources: Array<SearchSource> = [];
  finalizedActivities: Array<ToolActivity> = [];
  clearCount = 0;
  restartAllowed = true;
  failCreate = false;
  failFinalize = false;
  failRelayApplyOnce = false;
  recoverCount = 0;
  finalizationStarted = false;
  private finalizationGate: Promise<void> = Promise.resolve();
  private releaseFinalization: (() => void) | undefined = undefined;

  blockFinalization(): void {
    this.finalizationStarted = false;
    this.finalizationGate = new Promise<void>((resolve: () => void): void => {
      this.releaseFinalization = resolve;
    });
  }

  unblockFinalization(): void {
    if (this.releaseFinalization !== undefined) {
      this.releaseFinalization();
      this.releaseFinalization = undefined;
    }
  }

  async listSessions(): Promise<Array<ChatSession>> {
    const result: Array<ChatSession> = [];
    for (const session of this.sessions.values()) {
      result.push(session);
    }
    return result;
  }

  async getSession(sessionId: string): Promise<ChatSession | undefined> {
    return this.sessions.get(sessionId);
  }

  async saveSession(session: ChatSession): Promise<void> {
    this.sessions.set(session.id, session);
  }

  async deleteSession(sessionId: string): Promise<void> {
    this.sessions.delete(sessionId);
    this.messages.delete(sessionId);
    this.events.push('delete');
  }

  async clearSessions(): Promise<void> {
    this.sessions.clear();
    this.messages.clear();
    this.relayCandidates.clear();
    this.clearCount += 1;
    this.events.push('clear');
  }

  async listMessages(sessionId: string): Promise<Array<ChatMessage>> {
    return (this.messages.get(sessionId) ?? []).slice();
  }

  async saveMessages(messages: Array<ChatMessage>): Promise<void> {}
  async listAttachments(messageId: string): Promise<Array<Attachment>> { return (this.attachments.get(messageId) ?? []).slice(); }
  async listSearchSources(messageIds: Array<string>): Promise<Array<SearchSource>> {
    const result: Array<SearchSource> = [];
    for (let index = 0; index < this.sources.length; index += 1) {
      if (messageIds.indexOf(this.sources[index].messageId) >= 0) {
        result.push(this.sources[index]);
      }
    }
    return result;
  }
  async listToolActivities(messageIds: Array<string>): Promise<Array<ToolActivity>> {
    const result: Array<ToolActivity> = [];
    for (let index = 0; index < this.activities.length; index += 1) {
      if (messageIds.indexOf(this.activities[index].messageId) >= 0) {
        result.push(this.activities[index]);
      }
    }
    return result;
  }
  async saveAttachments(_attachments: Array<Attachment>): Promise<void> {}
  async saveSearchSources(_sources: Array<SearchSource>): Promise<void> {}
  async saveToolActivities(_activities: Array<ToolActivity>): Promise<void> {}

  async createStreamingTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    attachments: Array<Attachment>,
    _ownerId: string
  ): Promise<void> {
    if (this.failCreate) {
      throw new Error('fixture create failure');
    }
    this.sessions.set(session.id, session);
    this.attachments.set(userMessage.id, attachments.slice());
    const existing = this.messages.get(session.id) ?? [];
    this.messages.set(session.id, existing.concat([userMessage, assistantPlaceholder]));
    this.events.push('create');
  }

  async restartAssistantTurn(
    session: ChatSession,
    _userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    _ownerId: string
  ): Promise<boolean> {
    if (!this.restartAllowed) {
      return false;
    }
    this.sessions.set(session.id, session);
    const existing = this.messages.get(session.id) ?? [];
    const next: Array<ChatMessage> = [];
    for (let index = 0; index < existing.length; index += 1) {
      next.push(existing[index].id === assistantPlaceholder.id ? assistantPlaceholder : existing[index]);
    }
    this.messages.set(session.id, next);
    this.events.push('restart');
    return true;
  }

  async checkpointAssistantDraft(messageId: string, _ownerId: string, text: string, updatedAt: number): Promise<void> {
    for (const sessionId of this.messages.keys()) {
      const messages = this.messages.get(sessionId) ?? [];
      const next: Array<ChatMessage> = [];
      let changed = false;
      for (let index = 0; index < messages.length; index += 1) {
        const message = messages[index];
        if (message.id === messageId && message.role === 'assistant' && message.status === 'streaming') {
          next.push({
            id: message.id,
            sessionId: message.sessionId,
            role: message.role,
            text: text,
            status: message.status,
            modelKind: message.modelKind,
            modelId: message.modelId,
            reasoningEffort: message.reasoningEffort,
            inputTokens: message.inputTokens,
            outputTokens: message.outputTokens,
            totalTokens: message.totalTokens,
            createdAt: message.createdAt,
            updatedAt: updatedAt
          });
          changed = true;
        } else {
          next.push(message);
        }
      }
      if (changed) {
        this.messages.set(sessionId, next);
      }
    }
    this.events.push('checkpoint:' + messageId);
  }

  async finalizeAssistant(message: ChatMessage, sources: Array<SearchSource>, activities: Array<ToolActivity>, _ownerId: string): Promise<void> {
    this.finalizationStarted = true;
    await this.finalizationGate;
    if (this.failFinalize) {
      throw new Error('fixture finalization failure');
    }
    this.finalizedSources = sources.slice();
    for (let index = this.sources.length - 1; index >= 0; index -= 1) {
      if (this.sources[index].messageId === message.id) {
        this.sources.splice(index, 1);
      }
    }
    for (let index = 0; index < sources.length; index += 1) {
      this.sources.push(sources[index]);
    }
    this.finalizedActivities = activities.slice();
    for (let index = this.activities.length - 1; index >= 0; index -= 1) {
      if (this.activities[index].messageId === message.id) {
        this.activities.splice(index, 1);
      }
    }
    for (let index = 0; index < activities.length; index += 1) {
      this.activities.push(activities[index]);
    }
    const existing = this.messages.get(message.sessionId) ?? [];
    const next: Array<ChatMessage> = [];
    for (let index = 0; index < existing.length; index += 1) {
      next.push(existing[index].id === message.id ? message : existing[index]);
    }
    this.messages.set(message.sessionId, next);
    this.events.push('final:' + message.status);
  }

  async recoverInterruptedStreams(): Promise<number> {
    let recovered = 0;
    for (const sessionId of this.messages.keys()) {
      const messages = this.messages.get(sessionId) ?? [];
      const next: Array<ChatMessage> = [];
      for (let index = 0; index < messages.length; index += 1) {
        const message = messages[index];
        if (message.role === 'assistant' && message.status === 'streaming') {
          next.push({
            id: message.id,
            sessionId: message.sessionId,
            role: message.role,
            text: message.text,
            status: 'interrupted',
            modelKind: message.modelKind,
            modelId: message.modelId,
            reasoningEffort: message.reasoningEffort,
            inputTokens: message.inputTokens,
            outputTokens: message.outputTokens,
            totalTokens: message.totalTokens,
            createdAt: message.createdAt,
            updatedAt: message.updatedAt
          });
          recovered += 1;
        } else {
          next.push(message);
        }
      }
      this.messages.set(sessionId, next);
    }
    this.recoverCount += 1;
    return recovered;
  }

  async createRelayTurn(session: ChatSession, user: ChatMessage, assistant: ChatMessage, attachments: Array<Attachment>, clientTurnId: string, profileRevision: number): Promise<void> {
    await this.createStreamingTurn(session, user, assistant, attachments, clientTurnId);
    this.relayCandidates.set(assistant.id, {
      binding: { assistantMessageId: assistant.id, clientTurnId: clientTurnId, profileRevision: profileRevision, lastAppliedSequence: 0, state: 'submitting', cancelRequested: false },
      session: session,
      user: user,
      assistant: assistant,
      history: [],
      attachments: attachments.slice(),
      uploadIds: [],
      profileKind: assistant.modelKind === undefined ? 'terra' : assistant.modelKind
    });
  }

  async restartRelayAssistantTurn(session: ChatSession, user: ChatMessage, assistant: ChatMessage, clientTurnId: string, profileRevision: number): Promise<boolean> {
    const restarted = await this.restartAssistantTurn(session, user, assistant, clientTurnId);
    if (restarted) {
      this.relayCandidates.set(assistant.id, {
        binding: { assistantMessageId: assistant.id, clientTurnId: clientTurnId, profileRevision: profileRevision, lastAppliedSequence: 0, state: 'submitting', cancelRequested: false },
        session: session,
        user: user,
        assistant: assistant,
        history: [],
        attachments: [],
        uploadIds: [],
        profileKind: assistant.modelKind === undefined ? 'terra' : assistant.modelKind
      });
    }
    return restarted;
  }

  async bindRelayJob(assistantMessageId: string, clientTurnId: string, job: RelayJobDescriptor): Promise<RelayJobBinding> {
    const candidate = this.relayCandidates.get(assistantMessageId);
    const binding: RelayJobBinding = {
      assistantMessageId: assistantMessageId, clientTurnId: clientTurnId, relayJobId: job.id, profileRevision: job.profileRevision,
      lastAppliedSequence: 0, state: job.state, cancelRequested: candidate?.binding.cancelRequested ?? false
    };
    if (candidate !== undefined) {
      this.relayCandidates.set(assistantMessageId, {
        binding: binding,
        session: candidate.session,
        user: candidate.user,
        assistant: candidate.assistant,
        history: candidate.history.slice(),
        attachments: candidate.attachments.slice(),
        uploadIds: candidate.uploadIds.slice(),
        profileKind: candidate.profileKind
      });
    }
    return binding;
  }

  async setRelayUploadIds(assistantMessageId: string, clientTurnId: string, uploadIds: Array<string>): Promise<void> {
    const candidate = this.relayCandidates.get(assistantMessageId);
    if (candidate !== undefined && candidate.binding.clientTurnId === clientTurnId && candidate.binding.relayJobId === undefined) {
      this.relayCandidates.set(assistantMessageId, {
        binding: candidate.binding,
        session: candidate.session,
        user: candidate.user,
        assistant: candidate.assistant,
        history: candidate.history.slice(),
        attachments: candidate.attachments.slice(),
        uploadIds: uploadIds.slice(),
        profileKind: candidate.profileKind
      });
    }
  }

  async requestRelayCancellation(assistantMessageId: string, clientTurnId: string, _requestedAt: number): Promise<RelayJobBinding> {
    const candidate = this.relayCandidates.get(assistantMessageId);
    if (candidate === undefined || candidate.binding.clientTurnId !== clientTurnId) {
      throw new Error('fixture-only relay binding is unavailable');
    }
    const binding: RelayJobBinding = {
      assistantMessageId: candidate.binding.assistantMessageId,
      clientTurnId: candidate.binding.clientTurnId,
      relayJobId: candidate.binding.relayJobId,
      profileRevision: candidate.binding.profileRevision,
      lastAppliedSequence: candidate.binding.lastAppliedSequence,
      state: candidate.binding.state,
      cancelRequested: true
    };
    this.relayCandidates.set(assistantMessageId, {
      binding: binding, session: candidate.session, user: candidate.user, assistant: candidate.assistant,
      history: candidate.history.slice(), attachments: candidate.attachments.slice(), uploadIds: candidate.uploadIds.slice(), profileKind: candidate.profileKind
    });
    return binding;
  }

  async listRelayJobBindings(): Promise<Array<RelayJobBinding>> {
    const bindings: Array<RelayJobBinding> = [];
    for (const candidate of this.relayCandidates.values()) {
      if (candidate.binding.relayJobId === undefined || !this.acknowledgedRelayJobs.has(candidate.binding.relayJobId)) {
        bindings.push(candidate.binding);
      }
    }
    return bindings;
  }

  async listRelaySubmissionCandidates(): Promise<Array<RelaySubmissionCandidate>> {
    const candidates: Array<RelaySubmissionCandidate> = [];
    for (const candidate of this.relayCandidates.values()) {
      if (candidate.binding.relayJobId === undefined && candidate.binding.state === 'submitting' && !candidate.binding.cancelRequested) {
        candidates.push(candidate);
      }
    }
    return candidates;
  }

  async applyRelayEvent(binding: RelayJobBinding, event: RelayEvent, updatedAt: number): Promise<RelayEventApplyResult> {
    if (this.failRelayApplyOnce) {
      this.failRelayApplyOnce = false;
      throw new Error('fixture relay event persistence failure');
    }
    const candidate = this.relayCandidates.get(binding.assistantMessageId);
    const current = candidate === undefined ? binding : candidate.binding;
    if (event.seq <= current.lastAppliedSequence) {
      return { outcome: 'duplicate', binding: current, terminal: event.type === 'terminal' };
    }
    if (event.seq !== current.lastAppliedSequence + 1) {
      return { outcome: 'gap', binding: current, terminal: false };
    }
    if (event.type === 'tool_activity' && event.activity !== undefined) {
      this.activities.push({
        id: event.activity.id,
        messageId: binding.assistantMessageId,
        kind: event.activity.kind,
        displayText: event.activity.displayText,
        status: event.activity.status,
        createdAt: event.activity.createdAt
      });
    }
    for (const sessionId of this.messages.keys()) {
      const messages = this.messages.get(sessionId) ?? [];
      const next: Array<ChatMessage> = [];
      for (let index = 0; index < messages.length; index += 1) {
        const message = messages[index];
        if (message.id !== binding.assistantMessageId) { next.push(message); continue; }
        if (event.type === 'text_delta' && event.textDelta !== undefined) {
          next.push(copyMessageWith(message, message.text + event.textDelta, message.reasoningSummary, message.status, updatedAt));
        } else if (event.type === 'reasoning_summary_delta' && event.reasoningSummaryDelta !== undefined) {
          next.push(copyMessageWith(message, message.text, ((message.reasoningSummary ?? '') + event.reasoningSummaryDelta).substring(0, 4096), message.status, updatedAt));
        } else if (event.type === 'terminal' && event.terminalStatus !== undefined) {
          next.push(copyMessageWith(message, message.text, message.reasoningSummary, event.terminalStatus, updatedAt));
        } else { next.push(message); }
      }
      this.messages.set(sessionId, next);
    }
    const nextBinding: RelayJobBinding = {
      assistantMessageId: current.assistantMessageId, clientTurnId: current.clientTurnId, relayJobId: current.relayJobId,
      profileRevision: current.profileRevision, lastAppliedSequence: event.seq,
      state: event.type === 'terminal' && event.terminalStatus !== undefined ? event.terminalStatus : current.state,
      cancelRequested: current.cancelRequested
    };
    if (candidate !== undefined) {
      this.relayCandidates.set(binding.assistantMessageId, {
        binding: nextBinding,
        session: candidate.session,
        user: candidate.user,
        assistant: candidate.assistant,
        history: candidate.history.slice(),
        attachments: candidate.attachments.slice(),
        uploadIds: candidate.uploadIds.slice(),
        profileKind: candidate.profileKind
      });
    }
    return { outcome: 'applied', binding: nextBinding, terminal: event.type === 'terminal' };
  }

  async markRelayJobAcknowledged(binding: RelayJobBinding, _acknowledgedAt: number): Promise<void> {
    if (binding.relayJobId !== undefined) {
      this.acknowledgedRelayJobs.add(binding.relayJobId);
    }
  }
}

interface Fixture {
  orchestrator: ChatOrchestrator;
  repository: FakeRepository;
  network: FakeNetwork;
  settings: FakeSettings;
  scheduler: TestScheduler;
  draft: FakeAttachmentDraft | undefined;
  imageEncoder: FakeAttachmentEncoder | undefined;
  clock: TestClock;
}

function fixture(withMedia: boolean = false): Fixture {
  const repository = new FakeRepository();
  const network = new FakeNetwork();
  const settings = new FakeSettings();
  const scheduler = new TestScheduler();
  const clock = new TestClock();
  const draft = withMedia ? new FakeAttachmentDraft() : undefined;
  const imageEncoder = withMedia ? new FakeAttachmentEncoder() : undefined;
  return {
    orchestrator: new ChatOrchestrator(
      repository,
      network,
      settings,
      new DraftCheckpointController(repository, scheduler),
      draft === undefined || imageEncoder === undefined ? undefined : { draft: draft, imageEncoder: imageEncoder },
      new TestIds(),
      clock,
      scheduler
    ),
    repository: repository,
    network: network,
    settings: settings,
    scheduler: scheduler,
    draft: draft,
    imageEncoder: imageEncoder,
    clock: clock
  };
}

export async function verifyF3CreatesTurnWithSafeSettingsAndDynamicSnapshots(): Promise<void> {
  const value = fixture();
  const accepted = await value.orchestrator.send({ text: '第一条问题', modelKind: 'sol', effort: 'xhigh' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(accepted && snapshot.session !== undefined && snapshot.session.title === '第一条问题', 'The first question must create a deterministic local title.');
  assertCondition(snapshot.messages.length === 2 && snapshot.messages[0].status === 'completed' && snapshot.messages[1].status === 'streaming', 'A new turn must contain completed user and empty streaming assistant rows.');
  assertCondition(snapshot.messages[1].modelKind === 'sol' && snapshot.messages[1].reasoningEffort === 'xhigh', 'The assistant must snapshot selected model and effort.');
  assertCondition(value.network.requests.length === 1 && value.network.requests[0].baseUrl === 'https://example.com/v1' && value.network.requests[0].history.length === 0, 'The text stream must receive only safe settings and no target-turn history.');
  assertCondition(JSON.stringify(snapshot).indexOf('fixture-secret') < 0, 'View state must not expose plaintext credentials.');
}

export async function verifyF3SnapshotsEverySupportedModelEffortCombination(): Promise<void> {
  const kinds: Array<ModelKind> = ['terra', 'sol'];
  const efforts: Array<ReasoningEffort> = ['medium', 'high', 'xhigh'];
  for (let kindIndex = 0; kindIndex < kinds.length; kindIndex += 1) {
    for (let effortIndex = 0; effortIndex < efforts.length; effortIndex += 1) {
      const value = fixture();
      await value.orchestrator.send({ text: kinds[kindIndex] + '-' + efforts[effortIndex], modelKind: kinds[kindIndex], effort: efforts[effortIndex] });
      await settle();
      const assistant = value.orchestrator.getSnapshot().messages[1];
      assertCondition(
        assistant.modelKind === kinds[kindIndex] && assistant.reasoningEffort === efforts[effortIndex] &&
        value.network.requests[0].selection.profile.kind === kinds[kindIndex] && value.network.requests[0].selection.effort === efforts[effortIndex],
        'Every approved model/effort combination must snapshot identically for persistence and transport.'
      );
    }
  }
}

export async function verifyConfiguredModelsAreProjectedAndLegacySelectionFallsBack(): Promise<void> {
  const value = fixture();
  value.settings.setConfiguredModels(['sol']);
  await value.orchestrator.startNewSession();
  let snapshot = value.orchestrator.getSnapshot();
  assertCondition(
    snapshot.availableModelKinds.length === 1 && snapshot.availableModelKinds[0] === 'sol' && snapshot.selection?.profile.kind === 'sol',
    'The runtime must project only configured models and fall back from legacy Terra selection to Sol.'
  );
  assertCondition(await value.orchestrator.send({ text: 'fallback', modelKind: 'terra' }), 'A stale requested model must fall back to the configured profile.');
  await settle();
  assertCondition(value.network.requests[0].selection.profile.kind === 'sol', 'No request may be sent with an unconfigured profile.');
  value.network.emit({ kind: 'completed' });
  await settle();
  value.settings.setConfiguredModels(['terra']);
  await value.orchestrator.refreshConfiguration();
  snapshot = value.orchestrator.getSnapshot();
  assertCondition(
    snapshot.availableModelKinds.length === 1 && snapshot.availableModelKinds[0] === 'terra' && snapshot.selection?.profile.kind === 'terra',
    'Refreshing settings must replace removed choices and select the remaining configured profile.'
  );
}

export async function verifyF3CompletesAfterCheckpointAndCoalescesUi(): Promise<void> {
  const value = fixture();
  let published = 0;
  value.orchestrator.subscribe((): void => { published += 1; });
  await value.orchestrator.send({ text: '请回答' });
  await settle();
  value.network.emit({ kind: 'reasoningStarted' });
  value.network.emit({ kind: 'textDelta', delta: '答' });
  value.network.emit({ kind: 'textDelta', delta: '案' });
  await settle();
  assertCondition(value.scheduler.delays.indexOf(50) >= 0, 'Streaming UI changes must be coalesced on the 50 ms publisher.');
  assertCondition(published === 2, 'Coalesced streaming changes must not synchronously notify every event.');
  value.network.emit({ kind: 'completed' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  const checkpointIndex = indexOfPrefix(value.repository.events, 'checkpoint:');
  const finalIndex = indexOfPrefix(value.repository.events, 'final:completed');
  assertCondition(snapshot.request.phase === 'completed' && snapshot.messages[1].text === '答案' && snapshot.messages[1].status === 'completed', 'Completion must persist the final text without waiting for [DONE].');
  assertCondition(checkpointIndex >= 0 && checkpointIndex < finalIndex, 'Completion must flush the checkpoint before finalization.');
}

interface PublishedAssistantSnapshot {
  phase: string;
  text: string;
}

/** Proves the 50 ms publisher exposes received transport deltas, not a post-completion typewriter replay. */
export async function verifyF3PublishesReceivedDeltaBeforeCompletion(): Promise<void> {
  const value = fixture();
  const published: Array<PublishedAssistantSnapshot> = [];
  value.orchestrator.subscribe((state): void => {
    const assistant = state.messages.length === 0 ? undefined : state.messages[state.messages.length - 1];
    published.push({ phase: state.request.phase, text: assistant?.text ?? '' });
  });
  assertCondition(await value.orchestrator.send({ text: 'stream this response' }), 'A streaming turn must start.');
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'first real delta' });
  await settle();
  value.scheduler.fireAll();
  let liveDeltaWasPublished = false;
  for (let index = 0; index < published.length; index += 1) {
    if (published[index].phase === 'streaming' && published[index].text === 'first real delta') {
      liveDeltaWasPublished = true;
    }
  }
  assertCondition(
    liveDeltaWasPublished && value.orchestrator.getSnapshot().request.phase === 'streaming',
    'The coalesced UI must receive a real transport delta while the request is still streaming, before completion exists.'
  );
  value.network.emit({ kind: 'textDelta', delta: ' second delta' });
  value.network.emit({ kind: 'completed' });
  await settle();
  assertCondition(
    value.orchestrator.getSnapshot().messages[1].text === 'first real delta second delta',
    'Terminal rendering must preserve the same accumulated live text without a synthetic character-by-character replay.'
  );
}

export async function verifyF3StopCancelsAndFinalizesPartialText(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'stop me' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'partial' });
  await settle();
  value.clock.advance(300);
  assertCondition(await value.orchestrator.stop(), 'An active stream must be stoppable.');
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(value.network.cancellation.cancelled && snapshot.request.phase === 'cancelled' && snapshot.messages[1].status === 'cancelled' && snapshot.messages[1].text === 'partial', 'Stop must cancel transport and retain the partial answer as cancelled.');
}

export async function verifyF3MapsFailureToSafeManualRetryState(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'failure' });
  await settle();
  value.network.emit({ kind: 'failed', error: appError('authentication', 'Authentication failed. Check this model credential.', false, 'http_401') });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(snapshot.request.phase === 'failed' && snapshot.request.error?.kind === 'authentication' && snapshot.messages[1].status === 'failed', 'Provider failures must become safe terminal states with manual retry only.');
  assertCondition(
    !await value.orchestrator.restartAssistant(snapshot.messages[1].id),
    'Authentication and other non-retryable failures must not repeat the same request.'
  );
}

export async function verifyRelayCreateValidationFailureFinishesInsteadOfWaiting(): Promise<void> {
  const value = fixture();
  value.network.createFailure = new RelayOperationFailure(
    appError('invalidRequest', 'The relay rejected this request.', false, 'relay_request')
  );
  assertCondition(await value.orchestrator.send({ text: 'reject invalid relay create' }), 'The local relay turn must commit before a relay validation response.');
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(
    value.network.jobs.length === 1 && snapshot.request.phase === 'failed' &&
      snapshot.request.error?.kind === 'invalidRequest' && snapshot.request.error?.retryable === false &&
      snapshot.messages[1]?.status === 'failed',
    'A non-retryable relay create failure must finalize the placeholder instead of leaving it in preparing/offline state.'
  );
}

export async function verifyF3TerminalPersistenceBlocksStaleReloadAndNextSend(): Promise<void> {
  const value = fixture();
  let publishedPhase = value.orchestrator.getSnapshot().request.phase;
  value.orchestrator.subscribe((state): void => {
    publishedPhase = state.request.phase;
  });
  await value.orchestrator.send({ text: 'first turn' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'visible answer' });
  await settle();
  value.repository.blockFinalization();
  value.network.emit({ kind: 'completed' });
  await settle();
  value.scheduler.fireAll();
  const terminal = value.orchestrator.getSnapshot();
  const sessionId = terminal.session?.id ?? '';
  assertCondition(
    value.repository.finalizationStarted && terminal.messages[1].text === 'visible answer' &&
      terminal.messages[1].status === 'streaming' && (value.repository.messages.get(sessionId) ?? [])[1].status === 'streaming',
    'The visible streamed answer must remain non-terminal while the repository deliberately remains stale.'
  );
  assertCondition(
    publishedPhase !== 'completed',
    'A queued streaming UI task must not publish terminal idle state before final persistence settles.'
  );
  assertCondition(
    !await value.orchestrator.openSession(sessionId) && !await value.orchestrator.send({ text: 'must wait' }),
    'Session reload and the next send must remain gated until terminal persistence settles.'
  );
  value.repository.unblockFinalization();
  await settle();
  assertCondition(
    publishedPhase === 'completed' && (value.repository.messages.get(sessionId) ?? [])[1].status === 'completed' &&
      await value.orchestrator.send({ text: 'second turn' }),
    'After finalization, the completed row must be durable before the next turn is accepted.'
  );
}

export async function verifyF3TerminalPersistenceFailureRecoversDurableInterruptedAnswer(): Promise<void> {
  const value = fixture();
  value.repository.failFinalize = true;
  assertCondition(value.repository.failFinalize, 'The fixture must enable terminal persistence failure before sending.');
  await value.orchestrator.send({ text: 'keep the answer visible' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'answer retained after local save failure' });
  value.network.emit({ kind: 'completed' });
  await settle();

  const terminal = value.orchestrator.getSnapshot();
  const sessionId = terminal.session?.id ?? '';
  const durable = value.repository.messages.get(sessionId) ?? [];
  assertCondition(
    terminal.request.phase === 'interrupted' && terminal.request.error?.kind === 'storageFailure' &&
      terminal.request.error?.code === 'terminal_persistence',
    'A terminal RDB failure must publish a typed storage interruption; observed ' +
      terminal.request.phase + '/' + (terminal.request.error?.kind ?? 'none') + '/' +
      (terminal.request.error?.code ?? 'none') + '; recover=' + value.repository.recoverCount.toString() +
      '; events=' + value.repository.events.join(',') + '.'
  );
  assertCondition(
    terminal.messages[1].status === 'interrupted' &&
      terminal.messages[1].text === 'answer retained after local save failure',
    'A terminal RDB failure must keep the completed text visible instead of hiding it in memory.'
  );
  assertCondition(
    value.repository.recoverCount === 1 && durable[1].status === 'interrupted' &&
      durable[1].text === 'answer retained after local save failure',
    'The flushed answer must be converted from a stale streaming row to a durable interrupted row.'
  );
  assertCondition(
    await value.orchestrator.openSession(sessionId) &&
      value.orchestrator.getSnapshot().messages[1].text === 'answer retained after local save failure',
    'Reopening after terminal persistence recovery must retain the visible answer without a conversation switch workaround.'
  );
}

export async function verifyF3RetryReusesIdsAndExcludesTargetHistory(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'again' });
  await settle();
  value.network.emit({ kind: 'failed', error: appError('networkUnavailable', 'Unable to reach the service.', true, 'network') });
  await settle();
  const before = value.orchestrator.getSnapshot();
  assertCondition(await value.orchestrator.restartAssistant(before.messages[1].id), 'A failed assistant must allow manual retry.');
  await settle();
  const after = value.orchestrator.getSnapshot();
  assertCondition(after.messages.length === 2 && after.messages[0].id === before.messages[0].id && after.messages[1].id === before.messages[1].id, 'Manual retry must reuse the same user and assistant rows.');
  assertCondition(value.network.requests.length === 2 && value.network.requests[1].history.length === 0, 'Retry history must exclude the target user/assistant turn.');
}

export async function verifyF3RegenerateReusesCompletedIds(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'regenerate' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'old' });
  value.network.emit({ kind: 'completed' });
  await settle();
  const before = value.orchestrator.getSnapshot();
  assertCondition(await value.orchestrator.restartAssistant(before.messages[1].id), 'A completed assistant must allow regenerate.');
  await settle();
  const after = value.orchestrator.getSnapshot();
  assertCondition(after.messages[1].id === before.messages[1].id && after.messages[1].text === '' && after.messages[1].status === 'streaming', 'Regenerate must clear the same assistant row rather than branch history.');
}

export async function verifyF3RejectsDoubleSendWhileOneRunOwnsProcess(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'first' }), 'The first send must start.');
  assertCondition(!await value.orchestrator.send({ text: 'second' }), 'A second send must be rejected while one process-wide run is active.');
  assertCondition(value.repository.events.filter((event: string): boolean => event === 'create').length === 1, 'Double send must not create duplicate records.');
}

export async function verifyF3BackgroundInterruptsAndLateEventsCannotResurrect(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'background' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'before' });
  await settle();
  await value.orchestrator.onBackground();
  value.network.emit({ kind: 'textDelta', delta: 'late' });
  value.network.emit({ kind: 'completed' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(snapshot.request.phase === 'interrupted' && snapshot.messages[1].status === 'interrupted' && snapshot.messages[1].text === 'before', 'Background must interrupt, not resume, and ignore late stream callbacks.');
}

export async function verifyF3ClearInvalidatesRunBeforeRowsAndUi(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'clear' });
  await settle();
  await value.orchestrator.clearAllChats();
  value.network.emit({ kind: 'textDelta', delta: 'late' });
  value.network.emit({ kind: 'completed' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(value.network.cancellation.cancelled && value.repository.clearCount === 1 && snapshot.messages.length === 0 && snapshot.request.phase === 'idle', 'Clear must cancel run/checkpoint and prevent late callbacks from restoring data or UI.');
}

export async function verifyG1PersistsPerModelEffortAndDefersModelChangeToNextRequest(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'sol', effort: 'xhigh' }), 'Sol selection must be accepted while idle.');
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'terra', effort: 'high' }), 'Terra selection must keep its own effort.');
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'sol' }), 'Switching back must restore the saved Sol effort.');
  assertCondition(value.orchestrator.getSnapshot().selection?.profile.kind === 'sol' && value.orchestrator.getSnapshot().selection?.effort === 'xhigh', 'Per-model effort must survive model switches.');
  await value.orchestrator.send({ text: 'current request', modelKind: 'terra', effort: 'medium' });
  await settle();
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'sol' }), 'A model change during a run must prepare only the next request.');
  assertCondition(
    value.network.requests[0].selection.profile.kind === 'terra' && value.orchestrator.getSnapshot().selection?.profile.kind === 'sol',
    'The active transport snapshot must stay Terra while the page selection advances to Sol.'
  );
  assertCondition(
    value.orchestrator.getSnapshot().session?.modelKind === 'terra',
    'Changing the next-request selection must not relabel the active session before that model has sent a turn.'
  );
}

export async function verifyG3ListsRenamesDeletesAndReopensFullHistoryWhenIdle(): Promise<void> {
  const value = fixture();
  const older: ChatSession = { id: 'older', title: '旧会话', modelKind: 'terra', createdAt: 1, updatedAt: 10 };
  const newest: ChatSession = { id: 'newest', title: '新会话', modelKind: 'sol', createdAt: 2, updatedAt: 20 };
  value.repository.sessions.set(older.id, older);
  value.repository.sessions.set(newest.id, newest);
  value.repository.messages.set(newest.id, [
    completedUser('user-history', newest.id, '历史问题', 2),
    completedAssistant('assistant-history', newest.id, '历史回答', 3)
  ]);
  value.repository.sources.push({
    id: 'source-history', messageId: 'assistant-history', title: 'History source',
    url: 'https://example.com/history', domain: 'example.com'
  });
  const sessions = await value.orchestrator.listSessions();
  assertCondition(sessions.length === 2 && sessions[0].id === newest.id, 'Drawer sessions must be sorted by most recent update.');
  assertCondition(await value.orchestrator.openSession(newest.id), 'An idle drawer action must reopen the chosen session.');
  assertCondition(value.orchestrator.getSnapshot().messages.length === 2, 'Reopen must load the complete local session history, not only a preview.');
  assertCondition(
    value.orchestrator.getSnapshot().messageSources.length === 1 &&
    value.orchestrator.getSnapshot().messageSources[0].messageId === 'assistant-history',
    'Reopening history must restore typed sources through a message-id projection.'
  );
  assertCondition(await value.orchestrator.renameSession(newest.id, '已重命名会话'), 'Idle rename must persist through the runtime boundary.');
  assertCondition((await value.orchestrator.listSessions())[0].title === '已重命名会话', 'Renamed session title must appear in the next sorted drawer projection.');
  assertCondition(await value.orchestrator.deleteSession(newest.id), 'Idle delete must be accepted.');
  assertCondition((await value.orchestrator.listSessions()).length === 1 && value.orchestrator.getSnapshot().messages.length === 0, 'Deleting the open session must clear the visible projection without affecting other history.');
}

export async function verifyG3ReopenedFailedHistoryDoesNotInventRetryability(): Promise<void> {
  const value = fixture();
  const session: ChatSession = { id: 'failed-history', title: '失败历史', modelKind: 'terra', createdAt: 1, updatedAt: 2 };
  const failedAssistant: ChatMessage = {
    id: 'assistant-failed-history', sessionId: session.id, role: 'assistant', text: '', status: 'failed',
    createdAt: 2, updatedAt: 2
  };
  value.repository.sessions.set(session.id, session);
  value.repository.messages.set(session.id, [
    completedUser('user-failed-history', session.id, '历史失败问题', 1),
    failedAssistant
  ]);
  assertCondition(await value.orchestrator.openSession(session.id), 'An idle failed session must still reopen for inspection.');
  assertCondition(
    !await value.orchestrator.restartAssistant(failedAssistant.id),
    'A reopened failed row has no persisted typed error and must not be treated as retryable by default.'
  );
}

export async function verifyI1OrdinaryResponsesKeepSearchAvailableButPersistNoActivity(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'explain a stable concept' }), 'An ordinary request must start.');
  await settle();
  assertCondition(value.network.requests.length === 1 && value.network.requests[0].webSearchEnabled === true, 'Every normal request must declare automatic web search before the model decides whether to use it.');
  value.network.emit({ kind: 'textDelta', delta: 'local answer' });
  value.network.emit({ kind: 'completed' });
  await settle();
  assertCondition(value.repository.finalizedSources.length === 0 && value.repository.finalizedActivities.length === 0, 'A model choice not to search must not invent sources or tool activity.');
}

export async function verifyI2SearchEventsPersistSafeSourcesAndActivity(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'latest news' });
  await settle();
  value.network.emit({ kind: 'searchStarted', searchAction: 'search', query: 'latest news' });
  value.network.emit({
    kind: 'searchSources',
    sources: [{
      id: 'source-1', messageId: value.orchestrator.getSnapshot().messages[1].id,
      title: 'Example News', url: 'https://example.com/news', domain: 'example.com', citationStart: 0, citationEnd: 8
    }]
  });
  value.network.emit({ kind: 'completed' });
  await settle();
  assertCondition(value.repository.finalizedSources.length === 1 && value.repository.finalizedSources[0].url === 'https://example.com/news', 'Decoded safe search sources must survive finalization.');
  assertCondition(value.repository.finalizedActivities.length === 1 && value.repository.finalizedActivities[0].status === 'completed', 'A real search must persist a concise completed tool activity.');
}

export async function verifyI3RetriesOnlyExplicitSearchIncompatibilityOnce(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'search capability' });
  await settle();
  value.network.emit({ kind: 'failed', error: appError('searchUnsupported', 'Search is unavailable.', false, 'web_search_unsupported') });
  await settle();
  assertCondition(
    value.network.requests.length === 2 && value.network.requests[0].webSearchEnabled === true && value.network.requests[1].webSearchEnabled === false,
    'Only an explicit web-search incompatibility may start one tool-free retry.'
  );
  assertCondition(value.orchestrator.getSnapshot().request.searchUnavailable === true, 'The view state must tell the UI that the retry has no network access.');
  value.network.emit({ kind: 'failed', error: appError('searchUnsupported', 'Search is unavailable.', false, 'web_search_unsupported') });
  await settle();
  assertCondition(value.network.requests.length === 2 && value.orchestrator.getSnapshot().request.phase === 'failed', 'A tool-free retry must never issue a third request.');
  assertCondition(value.repository.finalizedActivities.length === 1 && value.repository.finalizedActivities[0].status === 'failed', 'The fallback explanation must be persisted as a safe tool activity summary.');
}

export async function verifyI3DoesNotMisclassifyAuthenticationRateOrGenericInvalidRequest(): Promise<void> {
  const errors = [
    appError('authentication', 'Authentication failed.', false, 'http_401'),
    appError('rateLimited', 'Rate limited.', true, 'http_429'),
    appError('invalidRequest', 'The request was rejected.', false, 'invalid_request_error')
  ];
  for (let index = 0; index < errors.length; index += 1) {
    const value = fixture();
    await value.orchestrator.send({ text: 'do not downgrade' });
    await settle();
    value.network.emit({ kind: 'failed', error: errors[index] });
    await settle();
    assertCondition(value.network.requests.length === 1 && value.orchestrator.getSnapshot().request.phase === 'failed', 'Authentication, rate limits, and general invalid requests must remain normal failures.');
  }
}

export async function verifyH3SendsOnlyCurrentDraftImagesAndRetriesWithoutNewFiles(): Promise<void> {
  const value = fixture(true);
  assertCondition(value.draft !== undefined && value.imageEncoder !== undefined, 'The media fixture must provide a local composer and request encoder.');
  const picked = await value.orchestrator.addDraftPhotos();
  assertCondition(picked.kind === 'added' && value.orchestrator.listDraftAttachments().length === 1,
    'Photo acquisition must keep one normalized attachment in the unsent composer draft.');
  assertCondition(await value.orchestrator.send({ text: '' }), 'An image-only current message must be accepted.');
  await settle();
  const initial = value.network.requests[0];
  assertCondition(initial.currentImages.length === 1 && initial.history.length === 0 && initial.currentMessage.text === '',
    'Only the current user draft may become an in-memory input image; history remains text-only.');
  const user = value.orchestrator.getSnapshot().messages[0];
  const sentState = value.orchestrator.getSnapshot();
  assertCondition(
    (value.repository.attachments.get(user.id) ?? []).length === 1 && sentState.messageAttachments.length === 1 &&
      sentState.messageAttachments[0].messageId === user.id && value.orchestrator.listDraftAttachments().length === 0,
    'A successful send must transfer the normalized file into both persistence and the visible user-message projection.'
  );
  value.network.emit({ kind: 'failed', error: appError('networkUnavailable', 'Unable to reach the service.', true, 'network') });
  await settle();
  const assistant = value.orchestrator.getSnapshot().messages[1];
  assertCondition(await value.orchestrator.restartAssistant(assistant.id), 'The image turn must permit an ordinary manual retry.');
  await settle();
  assertCondition(
    value.network.requests.length === 2 && value.network.requests[1].currentImages.length === 1 &&
    (value.repository.attachments.get(user.id) ?? []).length === 1 && value.imageEncoder!.calls.length === 2,
    'Retry must re-encode the one persisted normalized image without creating another local attachment file or record.'
  );
  value.network.emit({ kind: 'failed', error: appError('networkUnavailable', 'Unable to reach the service.', true, 'network') });
  await settle();
  const sessionId = value.orchestrator.getSnapshot().session!.id;
  await value.orchestrator.startNewSession();
  assertCondition(await value.orchestrator.openSession(sessionId), 'The image session must reopen after its terminal failure.');
  const reopened = value.orchestrator.getSnapshot();
  assertCondition(reopened.messageAttachments.length === 1 && reopened.messageAttachments[0].messageId === user.id,
    'Reopening a session must reload persisted image metadata for the original user message.');
}

export async function verifyH3RestoresDraftWhenTurnPersistenceFails(): Promise<void> {
  const value = fixture(true);
  assertCondition(value.draft !== undefined, 'The media fixture must provide a local composer.');
  await value.orchestrator.addDraftCameraPhoto();
  value.repository.failCreate = true;
  assertCondition(!await value.orchestrator.send({ text: 'keep draft' }), 'A failed local turn transaction must reject before streaming.');
  assertCondition(value.orchestrator.listDraftAttachments().length === 1 && value.network.requests.length === 0,
    'A rejected local transaction must restore the current normalized draft instead of losing or duplicating its files.');
}

export async function verifyPreNetworkFailuresPublishTypedSafeRecoveryState(): Promise<void> {
  const storage = fixture(true);
  await storage.orchestrator.addDraftCameraPhoto();
  storage.repository.failCreate = true;
  assertCondition(!await storage.orchestrator.send({ text: 'local storage failure' }), 'A failed local turn transaction must reject before networking.');
  const storageState = storage.orchestrator.getSnapshot();
  assertCondition(
    storageState.request.phase === 'failed' && storageState.request.error?.kind === 'storageFailure' &&
      storageState.request.error?.code === 'preflight_storage' && storageState.messages.length === 0 && storage.network.requests.length === 0 &&
      storage.orchestrator.listDraftAttachments().length === 1,
    'A storage preflight failure must retain the draft and publish a typed retryable error without creating rows or a request.'
  );

  const configuration = fixture();
  configuration.settings.failLoad = true;
  assertCondition(!await configuration.orchestrator.send({ text: 'configuration failure' }), 'An unavailable local configuration must reject before networking.');
  const configurationState = configuration.orchestrator.getSnapshot();
  assertCondition(
    configurationState.request.phase === 'failed' && configurationState.request.error?.code === 'preflight_configuration' &&
      configurationState.messages.length === 0 && configuration.network.requests.length === 0,
    'A configuration preflight failure must be visible as a typed safe state before any turn is created.'
  );

  const media = fixture(true);
  await media.orchestrator.addDraftCameraPhoto();
  media.draft!.failFinalize = true;
  assertCondition(!await media.orchestrator.send({ text: 'media failure' }), 'An invalid local media draft must reject before networking.');
  const mediaState = media.orchestrator.getSnapshot();
  assertCondition(
    mediaState.request.phase === 'failed' && mediaState.request.error?.code === 'preflight_media' &&
      mediaState.messages.length === 0 && media.network.requests.length === 0,
    'A media preflight failure must be visible as a typed safe state before any turn is created.'
  );
}

function relayEventFor(event: ResponseStreamEvent, seq: number): RelayEvent {
  if (event.kind === 'textDelta') { return { seq: seq, type: 'text_delta', textDelta: event.delta }; }
  if (event.kind === 'searchSources') { return { seq: seq, type: 'sources', sources: event.sources }; }
  if (event.kind === 'searchStarted') { return { seq: seq, type: 'phase', phase: 'searching' }; }
  if (event.kind === 'completed') { return { seq: seq, type: 'terminal', terminalStatus: 'completed', usage: event.usage }; }
  if (event.kind === 'cancelled') { return { seq: seq, type: 'terminal', terminalStatus: 'cancelled' }; }
  if (event.kind === 'failed') { return { seq: seq, type: 'terminal', terminalStatus: 'failed', error: event.error }; }
  return { seq: seq, type: 'phase', phase: 'reasoning' };
}

function copyMessageWith(message: ChatMessage, text: string, reasoningSummary: string | undefined, status: MessageStatus, updatedAt: number): ChatMessage {
  return {
    id: message.id, sessionId: message.sessionId, role: message.role, text: text, status: status,
    modelKind: message.modelKind, modelId: message.modelId, reasoningEffort: message.reasoningEffort, reasoningSummary: reasoningSummary,
    inputTokens: message.inputTokens, outputTokens: message.outputTokens, totalTokens: message.totalTokens,
    createdAt: message.createdAt, updatedAt: updatedAt
  };
}

function copyProfile(profile: ModelProfile): ModelProfile {
  return {
    kind: profile.kind,
    modelId: profile.modelId,
    displayName: profile.displayName,
    keyAlias: profile.keyAlias,
    supportsVision: profile.supportsVision,
    supportsWebSearch: profile.supportsWebSearch,
    supportedEfforts: profile.supportedEfforts.slice()
  };
}

function completedUser(id: string, sessionId: string, text: string, createdAt: number): ChatMessage {
  return {
    id: id,
    sessionId: sessionId,
    role: 'user',
    text: text,
    status: 'completed',
    createdAt: createdAt,
    updatedAt: createdAt
  };
}

function completedAssistant(id: string, sessionId: string, text: string, createdAt: number): ChatMessage {
  return {
    id: id,
    sessionId: sessionId,
    role: 'assistant',
    text: text,
    status: 'completed',
    modelKind: 'sol',
    modelId: 'gpt-5.6-sol',
    reasoningEffort: 'medium',
    createdAt: createdAt,
    updatedAt: createdAt
  };
}

function draftImage(id: string, origin: 'photo' | 'camera', sessionId: string): NormalizedImage {
  return {
    id: id,
    origin: origin,
    mimeType: 'image/jpeg',
    normalizedPath: 'attachments/' + sessionId + '/' + id + '.jpg',
    thumbnailPath: 'attachments/' + sessionId + '/' + id + '-thumb.jpg',
    width: 32,
    height: 32,
    byteSize: 512,
    createdAt: 1
  };
}

function indexOfPrefix(values: Array<string>, prefix: string): number {
  for (let index = 0; index < values.length; index += 1) {
    if (values[index].indexOf(prefix) === 0) {
      return index;
    }
  }
  return -1;
}

async function settle(): Promise<void> {
  for (let index = 0; index < 32; index += 1) {
    await Promise.resolve();
  }
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

export interface ChatOrchestratorContractCase {
  name: string;
  verify: () => Promise<void>;
}

export async function verifyRelaySubmissionReplaysSafeSummaryAndTerminal(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'relay question' }), 'A relay turn must persist locally before submission.');
  await settle();
  assertCondition(value.network.jobs.length === 1 && value.network.jobs[0].clientTurnId.length > 0, 'Relay submission must use one durable idempotency key.');
  value.network.emitRelay({ seq: 1, type: 'phase', phase: 'reasoning' });
  value.network.emitRelay({ seq: 2, type: 'reasoning_summary_delta', reasoningSummaryDelta: '安全摘要' });
  value.network.emitRelay({ seq: 3, type: 'phase', phase: 'generating' });
  await settle();
  assertCondition(value.orchestrator.getSnapshot().request.phase === 'streaming', 'A relay generating phase must reach the visible generating state before text arrives.');
  value.network.emitRelay({ seq: 4, type: 'text_delta', textDelta: '已恢复答案' });
  value.network.emitRelay({ seq: 5, type: 'terminal', terminalStatus: 'completed' });
  await settle();
  const assistant = value.orchestrator.getSnapshot().messages[1];
  assertCondition(assistant.text === '已恢复答案' && assistant.reasoningSummary === '安全摘要' && assistant.status === 'completed', 'Relay events must persist safe text, summary, and terminal state in order.');
}

export async function verifyRelayToolActivityProjectsLiveAndAfterReopen(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'search progress' }), 'A relay turn must start before projecting activity.');
  await settle();
  const assistantId = value.orchestrator.getSnapshot().messages[1].id;
  value.network.emitRelay({ seq: 1, type: 'phase', phase: 'searching' });
  value.network.emitRelay({
    seq: 2,
    type: 'tool_activity',
    activity: { id: 'activity-start', messageId: assistantId, kind: 'webSearch', status: 'started', displayText: '正在搜索：可信查询', createdAt: 2 }
  });
  await settle();
  const active = value.orchestrator.getSnapshot();
  assertCondition(
    active.messageActivities.length === 1 && active.messageActivities[0].displayText === '正在搜索：可信查询' && active.request.phase === 'searching',
    'The next typed relay activity must update the same active ChatViewState row without page-local event reduction.'
  );
  value.network.emitRelay({
    seq: 3,
    type: 'tool_activity',
    activity: { id: 'activity-complete', messageId: assistantId, kind: 'webSearch', status: 'completed', displayText: '网络搜索完成，找到 2 个来源', createdAt: 3 }
  });
  value.network.emitRelay({ seq: 4, type: 'terminal', terminalStatus: 'completed' });
  await settle();
  const sessionId = value.orchestrator.getSnapshot().session!.id;
  assertCondition(await value.orchestrator.openSession(sessionId), 'A completed relay session must reopen from persisted records.');
  const reopened = value.orchestrator.getSnapshot();
  assertCondition(
    reopened.messageActivities.length === 2 && reopened.messageActivities[1].status === 'completed',
    'Reopening must project persisted typed activities for the completed timeline.'
  );
}

export async function verifyColdRecoveryResubmitsUnboundRelayTurnWithOriginalIdempotencyKey(): Promise<void> {
  const initial = fixture();
  initial.network.failCreate = true;
  assertCondition(await initial.orchestrator.send({ text: 'cold recovery question' }), 'The local relay turn must commit before its first create attempt.');
  await settle();
  assertCondition(initial.network.jobs.length === 1, 'The initial create failure must still preserve one attempted idempotency key.');
  const originalClientTurnId = initial.network.jobs[0].clientTurnId;

  const recoveryNetwork = new FakeNetwork();
  const recoveryScheduler = new TestScheduler();
  const recovered = new ChatOrchestrator(
    initial.repository,
    recoveryNetwork,
    initial.settings,
    new DraftCheckpointController(initial.repository, recoveryScheduler),
    undefined,
    new TestIds(),
    new TestClock(),
    recoveryScheduler
  );
  await recovered.recoverRelayJobs();
  await settle();
  assertCondition(
    recoveryNetwork.jobs.length === 1 && recoveryNetwork.jobs[0].clientTurnId === originalClientTurnId,
    'Cold recovery must recreate the same relay job with its persisted client-turn id.'
  );
  await recovered.recoverRelayJobs();
  await settle();
  assertCondition(recoveryNetwork.jobs.length === 1, 'Once bound, later recovery must replay instead of creating a second job.');
}

export async function verifyRelayCursorRejectsDuplicatesAndRepairsGaps(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'cursor question' }), 'A relay turn must start before cursor handling is exercised.');
  await settle();
  value.network.emitRelay({ seq: 1, type: 'text_delta', textDelta: 'A' });
  value.network.emitRelay({ seq: 1, type: 'text_delta', textDelta: 'duplicate' });
  value.network.emitRelay({ seq: 3, type: 'text_delta', textDelta: 'gap' });
  await settle();
  assertCondition(value.orchestrator.getSnapshot().messages[1].text === 'A', 'Duplicate and gap sequences must not append any visible text.');
  value.network.emitRelay({ seq: 2, type: 'text_delta', textDelta: 'B' });
  await settle();
  assertCondition(value.orchestrator.getSnapshot().messages[1].text === 'AB', 'The missing next sequence must resume the single durable answer.');
}

export async function verifyRelayEventPersistenceFailureRetainsTheDurableReplayCursor(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'persistence recovery question' }), 'A relay turn must start before its local event write can fail.');
  await settle();
  value.repository.failRelayApplyOnce = true;
  value.network.emitRelay({ seq: 1, type: 'text_delta', textDelta: 'replayed' });
  await settle();
  const assistantId = value.orchestrator.getSnapshot().messages[1].id;
  const afterFailure = (await value.repository.listRelayJobBindings())[0];
  assertCondition(
    value.orchestrator.getSnapshot().messages[1].status === 'streaming' && afterFailure.lastAppliedSequence === 0,
    'A failed local relay-event write must keep the assistant streaming and preserve its unapplied replay cursor.'
  );
  await value.orchestrator.onForeground();
  await settle();
  value.network.emitRelay({ seq: 1, type: 'text_delta', textDelta: 'replayed' });
  await settle();
  assertCondition(
    value.orchestrator.getSnapshot().messages[1].id === assistantId && value.orchestrator.getSnapshot().messages[1].text === 'replayed',
    'Foreground recovery must replay the failed event once against the original assistant row.'
  );
}

export async function verifyBackgroundPreservesRelayJobAndForegroundReplaysIt(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'background question' }), 'A relay job must exist before background recovery is tested.');
  await settle();
  await value.orchestrator.onBackground();
  assertCondition(value.orchestrator.getSnapshot().messages[1].status === 'streaming', 'Background must checkpoint/close only the local subscription, never locally interrupt the relay answer.');
  assertCondition((await value.repository.listRelayJobBindings()).length === 1, 'Background must retain the durable relay binding and cursor.');
  const replayCountBeforeForeground = value.network.replayCount;
  await value.orchestrator.onForeground();
  await settle();
  assertCondition(value.network.replayCount > replayCountBeforeForeground, 'Foreground/network recovery must replay the retained relay job rather than create another turn.');
}

export async function verifyNetworkAvailabilityReplaysTheActiveRelayJob(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'network recovery question' }), 'A relay job must exist before network recovery is tested.');
  await settle();
  await value.orchestrator.onBackground();
  const replayCountBeforeNetwork = value.network.replayCount;
  await value.orchestrator.onNetworkAvailable();
  await settle();
  assertCondition(
    value.network.replayCount > replayCountBeforeNetwork,
    'A network-available callback must replay the active bound relay job, which is intentionally excluded from cold recovery.'
  );
}

export async function verifyTerminalAcknowledgementRetriesAfterColdStart(): Promise<void> {
  const initial = fixture();
  initial.network.failAcknowledgement = true;
  assertCondition(await initial.orchestrator.send({ text: 'ack retry question' }), 'A relay turn must be created before terminal acknowledgement testing.');
  await settle();
  initial.network.emitRelay({ seq: 1, type: 'terminal', terminalStatus: 'completed' });
  await settle();
  assertCondition(initial.network.acknowledgements.length === 1, 'The live terminal path must attempt acknowledgement after local persistence.');

  const recoveryNetwork = new FakeNetwork();
  const recoveryScheduler = new TestScheduler();
  const recovered = new ChatOrchestrator(initial.repository, recoveryNetwork, initial.settings,
    new DraftCheckpointController(initial.repository, recoveryScheduler), undefined, new TestIds(), new TestClock(), recoveryScheduler);
  await recovered.recoverRelayJobs();
  await settle();
  assertCondition(recoveryNetwork.acknowledgements.length === 1, 'A terminal cursor left unacknowledged by a crash/failure must be acknowledged on cold recovery.');
  assertCondition((await initial.repository.listRelayJobBindings()).length === 0, 'A successful retry must mark the local terminal binding acknowledged.');
}

export async function verifyColdRecoveryReusesPersistedUploadIds(): Promise<void> {
  const initial = fixture(true);
  initial.network.failCreate = true;
  await initial.orchestrator.addDraftCameraPhoto();
  assertCondition(await initial.orchestrator.send({ text: 'image retry question' }), 'An image relay turn must persist before create response loss.');
  await settle();
  const originalClientTurnId = initial.network.jobs[0].clientTurnId;
  assertCondition(initial.network.uploadCount === 1, 'The initial attempt must upload the current image once.');

  const recoveryNetwork = new FakeNetwork();
  const recoveryScheduler = new TestScheduler();
  const recovered = new ChatOrchestrator(initial.repository, recoveryNetwork, initial.settings,
    new DraftCheckpointController(initial.repository, recoveryScheduler), undefined, new TestIds(), new TestClock(), recoveryScheduler);
  await recovered.recoverRelayJobs();
  await settle();
  assertCondition(recoveryNetwork.uploadCount === 0, 'A recovered unbound submission must reuse persisted upload ids instead of uploading image bytes again.');
  assertCondition(
    recoveryNetwork.jobs.length === 1 && recoveryNetwork.jobs[0].clientTurnId === originalClientTurnId && recoveryNetwork.jobs[0].uploadIds[0] === 'upload-1',
    'Cold recovery must submit the original client-turn id with its original upload identity.'
  );
}

export async function verifyNewChatPublishesImmediatelyWithCurrentSelection(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'existing chat' });
  await settle();
  value.network.emitRelay({ seq: 1, type: 'terminal', terminalStatus: 'completed' });
  await settle();
  const loadsBeforeNewChat = value.settings.loadCount;
  const selectedKind = value.orchestrator.getSnapshot().selection?.profile.kind;
  const newChat = value.orchestrator.startNewSession();
  const immediate = value.orchestrator.getSnapshot();
  assertCondition(
    immediate.session === undefined && immediate.messages.length === 0 && immediate.request.phase === 'idle' &&
      immediate.selection?.profile.kind === selectedKind,
    'New chat must synchronously publish the empty state while retaining the ready in-memory selection.'
  );
  await newChat;
  assertCondition(value.settings.loadCount === loadsBeforeNewChat, 'Header new chat must not wait for Relay profile/auth settings work when selection is ready.');
}

export async function verifyNewChatKeepsItsEmptyStateWhenBootstrapConfigurationFails(): Promise<void> {
  const value = fixture();
  value.settings.failLoad = true;
  let rejected = false;
  try {
    await value.orchestrator.startNewSession();
  } catch (_) {
    rejected = true;
  }
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(
    !rejected && snapshot.session === undefined && snapshot.messages.length === 0 && snapshot.request.phase === 'idle' &&
      snapshot.selection === undefined,
    'A bootstrap configuration failure must leave the completed empty New Chat state intact and must not reject into page-level generic request copy.'
  );
}

export async function verifySendAndStopBothPublishImmediately(): Promise<void> {
  const value = fixture();
  const firstSend = value.orchestrator.send({ text: 'tap once' });
  assertCondition(value.orchestrator.getSnapshot().request.phase === 'preparing', 'The same UI turn as Send must publish the existing Stop state.');
  assertCondition(!(await value.orchestrator.send({ text: 'tap twice' })), 'A rapid second Send must be ignored before it can create a duplicate turn.');
  await firstSend;
  await settle();
  assertCondition(value.network.jobs.length === 1, 'Rapid send taps must create exactly one idempotent relay job.');
  assertCondition(await value.orchestrator.stop(), 'The visible Stop action may be tapped immediately.');
  const stopped = value.orchestrator.getSnapshot();
  assertCondition(
    stopped.request.phase === 'cancelled' && stopped.messages[1].status === 'cancelled',
    'The first Stop tap must immediately finalize the local turn instead of waiting for a later transport timeout.'
  );
  await settle();
  assertCondition(value.network.cancelCount === 1, 'The terminal local Stop path must still request relay cancellation in the background.');
}

export async function verifyPreflightStopRestoresTheComposerImmediately(): Promise<void> {
  const value = fixture();
  const firstSend = value.orchestrator.send({ text: 'cancel before preflight' });
  assertCondition(await value.orchestrator.stop(), 'The first Stop tap must be accepted while the immediate Stop surface is still in preflight.');
  assertCondition(value.orchestrator.getSnapshot().request.phase === 'idle', 'Preflight Stop must return the composer to Send immediately rather than leaving an inert Stop control.');
  await firstSend;
  await settle();
  assertCondition(value.network.jobs.length === 0, 'A cancelled preflight must not create a relay job after queued settings work resumes.');
}

export async function verifyEarlyStopPersistsIntentAndColdRecoveryDoesNotResubmit(): Promise<void> {
  const value = fixture();
  value.network.blockCreate();
  assertCondition(await value.orchestrator.send({ text: 'cancel before bind' }), 'A relay turn must durably persist before its job response can be delayed.');
  await settle();
  assertCondition(value.network.jobs.length === 1 && value.network.replayCount === 0, 'The fixture must hold before a relay job id is bound.');
  assertCondition(await value.orchestrator.stop(), 'The first Stop tap must be accepted before binding.');
  const cancelledBinding = (await value.repository.listRelayJobBindings())[0];
  assertCondition(
    cancelledBinding.relayJobId === undefined && cancelledBinding.cancelRequested &&
      value.orchestrator.getSnapshot().request.phase === 'cancelled',
    'Pre-bind Stop must durably record cancellation intent and locally finish the placeholder.'
  );
  const recoveryNetwork = new FakeNetwork();
  const recoveryScheduler = new TestScheduler();
  const recovered = new ChatOrchestrator(value.repository, recoveryNetwork, value.settings,
    new DraftCheckpointController(value.repository, recoveryScheduler), undefined, new TestIds(), new TestClock(), recoveryScheduler);
  await recovered.recoverRelayJobs();
  await settle();
  assertCondition(recoveryNetwork.jobs.length === 0, 'Cold recovery must not resubmit an unbound turn with persisted cancellation intent.');
  value.network.unblockCreate();
  await settle();
  assertCondition(value.network.cancelCount === 1 && value.network.replayCount === 0, 'A create already in flight may only be cancelled after binding; it must never start replay.');
}

export async function verifyStopDoesNotWaitForRelayCancellation(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'cancel without network wait' }), 'A relay turn must start before cancellation timing is tested.');
  await settle();
  value.network.blockCancel();
  let stopResolved = false;
  const stop = value.orchestrator.stop().then((): void => { stopResolved = true; });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(
    stopResolved && snapshot.request.phase === 'cancelled' && snapshot.messages[1].status === 'cancelled',
    'Stop must finish the local turn before a delayed relay cancellation response resolves.'
  );
  value.network.unblockCancel();
  await stop;
  await settle();
  assertCondition(value.network.cancelCount === 1, 'The delayed relay cancellation must continue after the local terminal state is committed.');
}

export const CHAT_ORCHESTRATOR_CONTRACT_CASES: Array<ChatOrchestratorContractCase> = [
  { name: 'publishes a new chat immediately without profile refresh', verify: verifyNewChatPublishesImmediatelyWithCurrentSelection },
  { name: 'keeps a completed new chat empty when bootstrap configuration fails', verify: verifyNewChatKeepsItsEmptyStateWhenBootstrapConfigurationFails },
  { name: 'publishes Send-to-Stop and first-tap Stop-to-terminal immediately', verify: verifySendAndStopBothPublishImmediately },
  { name: 'restores Send immediately when Stop cancels a preflight request', verify: verifyPreflightStopRestoresTheComposerImmediately },
  { name: 'persists pre-bind Stop intent and excludes it from cold recovery submission', verify: verifyEarlyStopPersistsIntentAndColdRecoveryDoesNotResubmit },
  { name: 'finishes Stop locally without waiting for relay cancellation', verify: verifyStopDoesNotWaitForRelayCancellation },
  { name: 'submits idempotent relay turns and applies safe replay summaries transactionally', verify: verifyRelaySubmissionReplaysSafeSummaryAndTerminal },
  { name: 'projects typed relay tool activity live and after session reopen', verify: verifyRelayToolActivityProjectsLiveAndAfterReopen },
  { name: 'recovers unbound relay submissions with their original idempotency key', verify: verifyColdRecoveryResubmitsUnboundRelayTurnWithOriginalIdempotencyKey },
  { name: 'rejects duplicate relay sequences and repairs a replay gap', verify: verifyRelayCursorRejectsDuplicatesAndRepairsGaps },
  { name: 'retains the replay cursor after a local relay-event persistence failure', verify: verifyRelayEventPersistenceFailureRetainsTheDurableReplayCursor },
  { name: 'keeps relay jobs active across background and replays on foreground', verify: verifyBackgroundPreservesRelayJobAndForegroundReplaysIt },
  { name: 'replays the active relay job when network becomes available', verify: verifyNetworkAvailabilityReplaysTheActiveRelayJob },
  { name: 'retries terminal acknowledgement after cold-start recovery', verify: verifyTerminalAcknowledgementRetriesAfterColdStart },
  { name: 'reuses persisted relay upload ids after create response loss', verify: verifyColdRecoveryReusesPersistedUploadIds },
  { name: 'finalizes a rejected relay create instead of waiting forever', verify: verifyRelayCreateValidationFailureFinishesInsteadOfWaiting }
];
