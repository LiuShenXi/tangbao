import {
  ConnectionTestInput,
  ConnectionTestResult,
  OnboardingCommitInput,
  RelayAuthenticationOutcome,
  SafeConfigurationSnapshot,
  SettingsCommitInput
} from './ConfigurationContracts';
import { RelayLoginInput, RelayRegistrationInput } from './ConfigurationContracts';
import { ChatOrchestrator } from '../chat/ChatOrchestrator';
import { TokenUsageSummary } from '../../domain/usage/TokenUsagePolicy';
import { ModelKind } from '../../domain/model/ModelProfile';

/**
 * Page-facing subset of the injected application service. It deliberately has
 * no platform context and no operation that can re-display a saved credential.
 */
export interface ConfigurationPageService {
  loadSnapshot(): Promise<SafeConfigurationSnapshot>;
  /** Returns locally persisted, completed-response usage only. */
  loadUsageSummary(): Promise<TokenUsageSummary>;
  test(input: ConnectionTestInput): Promise<ConnectionTestResult>;
  /** Invalidates one model's probe result, or both results when the shared endpoint changes. */
  invalidateTests(): void;
  invalidateModelTest(model: ModelKind): void;
  completeOnboarding(input: OnboardingCommitInput): Promise<void>;
  saveSettings(input: SettingsCommitInput): Promise<void>;
  clearModelCredential(model: ModelKind): Promise<void>;
  clearChats(): Promise<void>;
  resetAll(): Promise<void>;
  registerSensitiveDraftClearer(clearer: () => void): number;
  unregisterSensitiveDraftClearer(token: number): void;
  clearSensitiveDrafts(): void;
  register(input: RelayRegistrationInput): Promise<RelayAuthenticationOutcome>;
  login(input: RelayLoginInput): Promise<RelayAuthenticationOutcome>;
  signOut(): Promise<void>;
}

let pageService: ConfigurationPageService | undefined = undefined;
let chatPageService: ChatOrchestrator | undefined = undefined;

/**
 * The EntryAbility injects this process-local service after bootstrap. Unlike
 * AppStorage it cannot persist a context, secure-store object, or credential.
 */
export function installConfigurationPageService(service: ConfigurationPageService): void {
  pageService = service;
}

export function clearConfigurationPageService(): void {
  pageService = undefined;
}

export function getConfigurationPageService(): ConfigurationPageService | undefined {
  return pageService;
}

/** The minimal Phase-F3 page hook exposes safe view state and commands only. */
export function installChatPageService(service: ChatOrchestrator): void {
  chatPageService = service;
}

export function clearChatPageService(): void {
  chatPageService = undefined;
}

export function getChatPageService(): ChatOrchestrator | undefined {
  return chatPageService;
}
