/** Internal profile keys. User-facing labels always come from the model catalog. */
export type ModelKind = 'sol' | 'terra' | 'grok';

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
  /** Server-issued safe profile revision used to bind an idempotent relay job. */
  relayProfileRevision?: number;
}

export interface DefaultModelDefinition {
  kind: ModelKind;
  modelId: string;
  baseUrl: string;
  keyAlias: string;
}

export interface ModelSelection {
  profile: ModelProfile;
  effort: ReasoningEffort;
}

export const REASONING_EFFORTS: Array<ReasoningEffort> = ['medium', 'high', 'xhigh'];
export const DEFAULT_MODEL_BASE_URL = 'https://api.monasapi.com/v1';

/**
 * Single source of truth for bundled models. Adding a model means adding one
 * entry here; configuration and chat labels use the actual model identifier,
 * never a product-family nickname such as "Terra" or "Sol".
 */
export const DEFAULT_MODEL_CATALOG: Array<DefaultModelDefinition> = [
  { kind: 'sol', modelId: 'gpt-5.6-sol', baseUrl: DEFAULT_MODEL_BASE_URL, keyAlias: 'tangbao.api_key.gpt-5.6-sol' },
  { kind: 'terra', modelId: 'gpt-5.6-terra', baseUrl: DEFAULT_MODEL_BASE_URL, keyAlias: 'tangbao.api_key.gpt-5.6-terra' },
  { kind: 'grok', modelId: 'grok-4.5', baseUrl: DEFAULT_MODEL_BASE_URL, keyAlias: 'tangbao.api_key.grok-4.5' }
];

export const DEFAULT_MODEL_PROFILES: Array<ModelProfile> = [
  profileFromDefinition(DEFAULT_MODEL_CATALOG[0]),
  profileFromDefinition(DEFAULT_MODEL_CATALOG[1]),
  profileFromDefinition(DEFAULT_MODEL_CATALOG[2])
];

/** Compatibility exports for non-UI callers; labels remain the model IDs. */
export const SOL_MODEL_PROFILE: ModelProfile = DEFAULT_MODEL_PROFILES[0];
export const TERRA_MODEL_PROFILE: ModelProfile = DEFAULT_MODEL_PROFILES[1];
export const GROK_MODEL_PROFILE: ModelProfile = DEFAULT_MODEL_PROFILES[2];

export function isReasoningEffort(value: string): boolean {
  return value === 'medium' || value === 'high' || value === 'xhigh';
}

export function isModelKind(value: string): boolean {
  return value === 'sol' || value === 'terra' || value === 'grok';
}

export function defaultModelDefinition(kind: ModelKind): DefaultModelDefinition {
  for (let index = 0; index < DEFAULT_MODEL_CATALOG.length; index += 1) {
    if (DEFAULT_MODEL_CATALOG[index].kind === kind) {
      return DEFAULT_MODEL_CATALOG[index];
    }
  }
  return DEFAULT_MODEL_CATALOG[0];
}

export function defaultModelProfile(kind: ModelKind): ModelProfile {
  return profileFromDefinition(defaultModelDefinition(kind));
}

export function displayModelName(kind: ModelKind | undefined): string {
  return kind === undefined ? '' : defaultModelDefinition(kind).modelId;
}

export function findModelProfile(profiles: Array<ModelProfile>, kind: ModelKind): ModelProfile | undefined {
  for (let index = 0; index < profiles.length; index += 1) {
    if (profiles[index].kind === kind) {
      return profiles[index];
    }
  }
  return undefined;
}

/** Resolves both the model and its key alias through the same profile. */
export function selectModel(profile: ModelProfile, effort: ReasoningEffort): ModelSelection | undefined {
  if (!supportsReasoningEffort(profile, effort)) {
    return undefined;
  }
  return { profile: profile, effort: effort };
}

export function resolveModelSelection(
  profiles: Array<ModelProfile>,
  kind: ModelKind,
  effort: ReasoningEffort
): ModelSelection | undefined {
  const profile = findModelProfile(profiles, kind);
  return profile === undefined ? undefined : selectModel(profile, effort);
}

export function supportsReasoningEffort(profile: ModelProfile, effort: ReasoningEffort): boolean {
  return profile.supportedEfforts.indexOf(effort) >= 0;
}

function profileFromDefinition(definition: DefaultModelDefinition): ModelProfile {
  return {
    kind: definition.kind,
    modelId: definition.modelId,
    displayName: definition.modelId,
    keyAlias: definition.keyAlias,
    supportsVision: true,
    supportsWebSearch: true,
    supportedEfforts: ['medium', 'high', 'xhigh']
  };
}
