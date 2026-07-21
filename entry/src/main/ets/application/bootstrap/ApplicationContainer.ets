import { common } from '@kit.AbilityKit';
import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';
import { ChatRepositoryPort } from '../../domain/ports/ChatPorts';
import { AppPreferences } from '../../infrastructure/preferences/AppPreferences';
import { AttachmentCleanupWorker } from '../../infrastructure/persistence/AttachmentCleanupWorker';
import { AttachmentFileStore } from '../../infrastructure/persistence/AttachmentFileStore';
import { AttachmentDataUrlEncoder } from '../../infrastructure/media/AttachmentDataUrlEncoder';
import { HarmonyImageCodec } from '../../infrastructure/media/HarmonyImageCodec';
import { ImageNormalizer } from '../../infrastructure/media/ImageNormalizer';
import { SystemMediaPicker } from '../../infrastructure/media/SystemMediaPicker';
import { RelationalChatRepository } from '../../infrastructure/persistence/RelationalChatRepository';
import { TangbaoDatabase } from '../../infrastructure/persistence/TangbaoDatabase';
import { ApiKeyVault } from '../../infrastructure/security/ApiKeyVault';
import { ConnectionProbe } from '../../infrastructure/network/ConnectionProbe';
import { NetworkKitStreamingGateway } from '../../infrastructure/network/NetworkKitStreamingAdapter';
import { ResponsesNetworkAdapter } from '../../infrastructure/network/ResponsesNetworkAdapter';
import { ResponsesStreamTransport } from '../../infrastructure/network/ResponsesStreamTransport';
import { DraftCheckpointController } from '../../infrastructure/persistence/DraftCheckpointController';
import { ConfigurationService } from '../configuration/ConfigurationService';
import { PreferencesChatRuntimeSettings } from '../chat/ChatRuntimeSettings';
import { ChatOrchestrator } from '../chat/ChatOrchestrator';
import { AttachmentDraftService } from '../media/AttachmentDraftService';
import { MediaAcquisitionService } from '../media/MediaAcquisitionService';
import { LocalUsageStatistics, RepositoryUsageHistoryReader } from '../usage/UsageStatistics';

/** A UI-safe startup projection: it contains configuration state, never values from secure storage. */
export interface ApplicationBootstrapState {
  onboardingRequired: boolean;
  baseUrl: string;
  lastModelKind: ModelKind;
  terraEffort: ReasoningEffort;
  solEffort: ReasoningEffort;
}

/**
 * Owns platform-backed adapters for the application lifetime. UI code receives
 * only ApplicationBootstrapState via AppStorage, never a Kit, Preferences
 * instance, Asset Store map, or credential value.
 */
export class ApplicationContainer {
  private readonly preferences: AppPreferences;
  private readonly vault: ApiKeyVault;
  private readonly database: TangbaoDatabase;
  private readonly chatRepository: RelationalChatRepository;
  private readonly chatOrchestrator: ChatOrchestrator;
  private readonly configurationService: ConfigurationService;

  constructor(context: common.UIAbilityContext) {
    this.preferences = new AppPreferences(context);
    this.vault = new ApiKeyVault();
    this.database = new TangbaoDatabase(context);
    const attachmentFiles = new AttachmentFileStore(context);
    const cleanup = new AttachmentCleanupWorker(this.database, attachmentFiles);
    this.chatRepository = new RelationalChatRepository(this.database, cleanup);
    const attachmentDraft = new AttachmentDraftService(
      new MediaAcquisitionService(
        new SystemMediaPicker(context, attachmentFiles),
        new ImageNormalizer(new HarmonyImageCodec(), attachmentFiles),
        attachmentFiles
      ),
      attachmentFiles
    );
    this.chatOrchestrator = new ChatOrchestrator(
      this.chatRepository,
      new ResponsesNetworkAdapter(new ResponsesStreamTransport(this.vault, new NetworkKitStreamingGateway())),
      new PreferencesChatRuntimeSettings(this.preferences, this.vault),
      new DraftCheckpointController(this.chatRepository),
      { draft: attachmentDraft, imageEncoder: new AttachmentDataUrlEncoder(context) }
    );
    this.configurationService = new ConfigurationService(
      this.preferences,
      this.vault,
      new ConnectionProbe(this.vault),
      this.chatRepository,
      this.chatOrchestrator,
      new LocalUsageStatistics(new RepositoryUsageHistoryReader(this.chatRepository))
    );
  }

  async initialize(): Promise<ApplicationBootstrapState> {
    await this.database.initialize();
    await this.chatRepository.recoverInterruptedStreams();
    // Failed file removal is retained in attachment_cleanup and retried later;
    // it must not make the rest of local chat history unavailable at startup.
    try {
      await this.chatRepository.drainPendingAttachmentCleanup();
    } catch (_) {}
    const bootstrapSettings = await this.preferences.loadForBootstrap();
    const settings = bootstrapSettings.settings;
    const terraConfigured = await this.vault.has('terra');
    const solConfigured = await this.vault.has('sol');
    return {
      // A valid persisted HTTPS root plus at least one fixed Asset Store alias is
      // the only Ready condition. The key bytes never enter bootstrap state.
      onboardingRequired: !bootstrapSettings.hasStrictBaseUrl || (!terraConfigured && !solConfigured),
      baseUrl: settings.baseUrl,
      lastModelKind: settings.lastModelKind,
      terraEffort: settings.terraEffort,
      solEffort: settings.solEffort
    };
  }

  /** Application stores receive the domain port, never an RDB or FileIO handle. */
  getChatRepository(): ChatRepositoryPort {
    return this.chatRepository;
  }

  getConfigurationService(): ConfigurationService {
    return this.configurationService;
  }

  getChatOrchestrator(): ChatOrchestrator {
    return this.chatOrchestrator;
  }

}
