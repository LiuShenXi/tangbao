/** The two model families supported by the first release. */
export type ModelKind = 'terra' | 'sol';

/**
 * This intentionally excludes low, max, and ultra. The value is used both by
 * model-selection UI and by the Responses request builder in a later phase.
 */
export type ReasoningEffort = 'medium' | 'high' | 'xhigh';

export interface ModelProfile {
  kind: ModelKind;
  modelId: string;
  displayName: string;
  /** Secure-store alias only; never an API key value. */
  keyAlias: string;
  supportsVision: boolean;
  supportsWebSearch: boolean;
  supportedEfforts: Array<ReasoningEffort>;
}

export interface ModelSelection {
  profile: ModelProfile;
  effort: ReasoningEffort;
}

export const REASONING_EFFORTS: Array<ReasoningEffort> = ['medium', 'high', 'xhigh'];

export const TERRA_MODEL_PROFILE: ModelProfile = {
  kind: 'terra',
  modelId: 'gpt-5.6-terra',
  displayName: 'Terra · 日常',
  keyAlias: 'tangbao.api_key.terra',
  supportsVision: true,
  supportsWebSearch: true,
  supportedEfforts: ['medium', 'high', 'xhigh']
};

export const SOL_MODEL_PROFILE: ModelProfile = {
  kind: 'sol',
  modelId: 'gpt-5.6-sol',
  displayName: 'Sol · 强力',
  keyAlias: 'tangbao.api_key.sol',
  supportsVision: true,
  supportsWebSearch: true,
  supportedEfforts: ['medium', 'high', 'xhigh']
};

export const DEFAULT_MODEL_PROFILES: Array<ModelProfile> = [TERRA_MODEL_PROFILE, SOL_MODEL_PROFILE];

export function isReasoningEffort(value: string): boolean {
  return value === 'medium' || value === 'high' || value === 'xhigh';
}

export function findModelProfile(profiles: Array<ModelProfile>, kind: ModelKind): ModelProfile | undefined {
  for (let index = 0; index < profiles.length; index += 1) {
    if (profiles[index].kind === kind) {
      return profiles[index];
    }
  }
  return undefined;
}

/**
 * Resolves both the model and the key alias through the same profile. This is
 * the contract that prevents a Sol request from using a Terra credential.
 */
export function selectModel(profile: ModelProfile, effort: ReasoningEffort): ModelSelection | undefined {
  if (!supportsReasoningEffort(profile, effort)) {
    return undefined;
  }
  return {
    profile: profile,
    effort: effort
  };
}

export function resolveModelSelection(
  profiles: Array<ModelProfile>,
  kind: ModelKind,
  effort: ReasoningEffort
): ModelSelection | undefined {
  const profile = findModelProfile(profiles, kind);
  if (profile === undefined) {
    return undefined;
  }
  return selectModel(profile, effort);
}

export function supportsReasoningEffort(profile: ModelProfile, effort: ReasoningEffort): boolean {
  for (let index = 0; index < profile.supportedEfforts.length; index += 1) {
    if (profile.supportedEfforts[index] === effort) {
      return true;
    }
  }
  return false;
}
