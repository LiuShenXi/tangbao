import { appError, AppError } from '../../domain/common/AppError';
import { SearchSource, TokenUsage, ToolActivity } from '../../domain/chat/ChatEntities';
import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';
import { RelayEvent, RelayJobDescriptor, RelayProfile, RelaySession } from '../../domain/relay/RelayContracts';
import { normalizeSearchSource } from '../../domain/chat/SearchSourcePolicy';

/**
 * Small closed decoder for the relay's normalized JSON. It intentionally uses
 * no dynamic object/indexed access: ArkTS must not receive provider JSON.
 */
export class RelayEventDecoder {
  decodeEvent(data: string, messageId: string): RelayEvent | undefined {
    const seq = numberField(data, 'seq');
    const type = stringField(data, 'type', 40);
    if (seq === undefined || seq <= 0 || type === undefined) {
      return undefined;
    }
    if (type === 'phase') {
      const phase = stringField(data, 'phase', 20);
      if (phase === 'preparing' || phase === 'reasoning' || phase === 'searching' || phase === 'generating') {
        return { seq: seq, type: 'phase', phase: phase };
      }
      return undefined;
    }
    if (type === 'reasoning_summary_delta') {
      const delta = safeDelta(stringField(data, 'delta', 1024), 512);
      return delta === undefined ? undefined : { seq: seq, type: 'reasoning_summary_delta', reasoningSummaryDelta: delta };
    }
    if (type === 'text_delta') {
      const delta = safeDelta(stringField(data, 'delta', 16384), 8192);
      return delta === undefined ? undefined : { seq: seq, type: 'text_delta', textDelta: delta };
    }
    if (type === 'tool_activity') {
      const activity = activityFor(data, messageId, seq);
      return activity === undefined ? undefined : { seq: seq, type: 'tool_activity', activity: activity };
    }
    if (type === 'sources') {
      return { seq: seq, type: 'sources', sources: sourcesFor(data, messageId) };
    }
    if (type === 'terminal') {
      const status = stringField(data, 'status', 20);
      if (status !== 'completed' && status !== 'failed' && status !== 'cancelled') {
        return undefined;
      }
      return { seq: seq, type: 'terminal', terminalStatus: status, usage: usageFor(data), error: status === 'failed' ? errorFor(data) : undefined };
    }
    return undefined;
  }

  decodeSession(data: string): RelaySession | undefined {
    const accessToken = stringField(data, 'accessToken', 4096);
    const accessTokenExpiresAt = numberField(data, 'accessTokenExpiresAt');
    const sessionId = stringField(data, 'sessionId', 160);
    if (accessToken === undefined || accessTokenExpiresAt === undefined || accessTokenExpiresAt <= 0 || sessionId === undefined) {
      return undefined;
    }
    return { accessToken: accessToken, accessTokenExpiresAt: accessTokenExpiresAt, sessionId: sessionId };
  }

  decodeRefreshToken(data: string): string | undefined {
    return stringField(data, 'refreshToken', 4096);
  }

  decodeJob(data: string): RelayJobDescriptor | undefined {
    const id = stringField(data, 'id', 160);
    const state = stringField(data, 'state', 20);
    const lastSequence = numberField(data, 'lastSequence');
    const profileRevision = numberField(data, 'profileRevision');
    if (id === undefined || lastSequence === undefined || lastSequence < 0 || profileRevision === undefined || profileRevision <= 0 ||
      (state !== 'queued' && state !== 'running' && state !== 'completed' && state !== 'failed' && state !== 'cancelled')) {
      return undefined;
    }
    const result: RelayJobDescriptor = { id: id, state: state, lastSequence: lastSequence, profileRevision: profileRevision };
    const terminalStatus = stringField(data, 'terminalStatus', 20);
    if (terminalStatus === 'completed' || terminalStatus === 'failed' || terminalStatus === 'cancelled') {
      result.terminalStatus = terminalStatus;
    }
    return result;
  }

  decodeProfiles(data: string): Array<RelayProfile> | undefined {
    if (data.indexOf('"profiles"') < 0) {
      return undefined;
    }
    const profiles = profilesFor(data);
    return profiles;
  }

  decodeProfile(data: string): RelayProfile | undefined {
    const profiles = profilesFor(data);
    return profiles.length === 1 ? profiles[0] : undefined;
  }
}

function profilesFor(data: string): Array<RelayProfile> {
  const result: Array<RelayProfile> = [];
  const objects = simpleObjects(data);
  for (let index = 0; index < objects.length; index += 1) {
    const kind = modelKind(stringField(objects[index], 'kind', 10));
    const baseUrl = stringField(objects[index], 'baseUrl', 2048);
    const modelId = stringField(objects[index], 'modelId', 128);
    const displayName = safeText(stringField(objects[index], 'displayName', 64), 64);
    const effort = reasoningEffort(stringField(objects[index], 'effort', 10));
    const revision = numberField(objects[index], 'revision');
    const keyConfigured = booleanField(objects[index], 'keyConfigured');
    if (kind !== undefined && baseUrl !== undefined && modelId !== undefined && displayName !== undefined && effort !== undefined && revision !== undefined && revision > 0 && keyConfigured !== undefined) {
      result.push({ kind: kind, baseUrl: baseUrl, modelId: modelId, displayName: displayName, effort: effort, revision: revision, keyConfigured: keyConfigured });
    }
  }
  return result;
}

function activityFor(data: string, messageId: string, seq: number): ToolActivity | undefined {
  const kind = stringField(data, 'kind', 20);
  const status = stringField(data, 'status', 20);
  const displayText = safeText(stringField(data, 'displayText', 240), 240);
  if (kind !== 'webSearch' || (status !== 'started' && status !== 'completed' && status !== 'failed') || displayText === undefined) {
    return undefined;
  }
  return { id: messageId + '-relay-activity-' + seq.toString(), messageId: messageId, kind: 'webSearch', status: status, displayText: displayText, createdAt: Date.now() };
}

function sourcesFor(data: string, messageId: string): Array<SearchSource> {
  const result: Array<SearchSource> = [];
  const objects = simpleObjects(data);
  for (let index = 0; index < objects.length && result.length < 20; index += 1) {
    const url = stringField(objects[index], 'url', 2048);
    if (url === undefined) {
      continue;
    }
    const normalized = normalizeSearchSource(
      messageId + '-relay-source-' + (result.length + 1).toString(),
      messageId,
      {
        url: url,
        title: stringField(objects[index], 'title', 240),
        citationStart: numberField(objects[index], 'citationStart'),
        citationEnd: numberField(objects[index], 'citationEnd')
      }
    );
    if (normalized !== undefined) {
      result.push(normalized);
    }
  }
  return result;
}

function usageFor(data: string): TokenUsage | undefined {
  const inputTokens = numberField(data, 'inputTokens');
  const outputTokens = numberField(data, 'outputTokens');
  const totalTokens = numberField(data, 'totalTokens');
  if (inputTokens === undefined || outputTokens === undefined || totalTokens === undefined || inputTokens < 0 || outputTokens < 0 || totalTokens < 0) {
    return undefined;
  }
  return { inputTokens: inputTokens, outputTokens: outputTokens, totalTokens: totalTokens };
}

function errorFor(data: string): AppError {
  const code = safeCode(stringField(data, 'code', 80));
  const retryable = booleanField(data, 'retryable');
  if (code === 'authentication' || code === 'auth' || code === 'upstream_auth' || code === 'session_revoked') {
    return appError('authentication', 'Authentication is required before this response can continue.', retryable === true, code);
  }
  if (code === 'rate_limited') {
    return appError('rateLimited', 'The service is busy. Please retry later.', retryable === undefined ? true : retryable, code);
  }
  if (code === 'timeout') {
    return appError('timeout', 'The response reached the service time limit.', retryable === undefined ? true : retryable, code);
  }
  if (code === 'profile_missing' || code === 'profile_revision_mismatch' || code === 'delivery_expired') {
    return appError('invalidRequest', 'The relay request can no longer be completed.', retryable === true, code);
  }
  if (code === 'upstream_unavailable' || code === 'relay_restart' || code === 'internal' || code === 'network') {
    return appError('networkUnavailable', 'The relay is temporarily unavailable.', retryable === undefined ? true : retryable, code);
  }
  return appError('unknown', 'The response could not be completed.', retryable === undefined ? true : retryable, code);
}

function stringField(data: string, name: string, maximum: number): string | undefined {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const expression = new RegExp('"' + escaped + '"\\s*:\\s*"((?:\\\\.|[^"\\\\])*)"');
  const matched = expression.exec(data);
  if (matched === null) {
    return undefined;
  }
  const decoded = decodeJsonString(matched[1]);
  return decoded.length > maximum ? undefined : decoded;
}

function numberField(data: string, name: string): number | undefined {
  const expression = new RegExp('"' + name + '"\\s*:\\s*(-?[0-9]+)');
  const matched = expression.exec(data);
  if (matched === null) {
    return undefined;
  }
  const value = Number(matched[1]);
  return Number.isInteger(value) && Number.isFinite(value) ? value : undefined;
}

function booleanField(data: string, name: string): boolean | undefined {
  const expression = new RegExp('"' + name + '"\\s*:\\s*(true|false)');
  const matched = expression.exec(data);
  return matched === null ? undefined : matched[1] === 'true';
}

function decodeJsonString(value: string): string {
  let result = '';
  for (let index = 0; index < value.length; index += 1) {
    const character = value.charAt(index);
    if (character !== '\\' || index + 1 >= value.length) {
      result += character;
      continue;
    }
    index += 1;
    const escaped = value.charAt(index);
    if (escaped === 'n') { result += '\n'; }
    else if (escaped === 'r') { result += '\r'; }
    else if (escaped === 't') { result += '\t'; }
    else if (escaped === 'b') { result += '\b'; }
    else if (escaped === 'f') { result += '\f'; }
    else if (escaped === 'u' && index + 4 < value.length) {
      const hex = value.substring(index + 1, index + 5);
      if (/^[0-9A-Fa-f]{4}$/.test(hex)) { result += String.fromCharCode(parseInt(hex, 16)); index += 4; }
    } else { result += escaped; }
  }
  return result;
}

function simpleObjects(data: string): Array<string> {
  const result: Array<string> = [];
  const expression = /\{[^{}]{1,8192}\}/g;
  let matched = expression.exec(data);
  while (matched !== null && result.length < 20) {
    result.push(matched[0]);
    matched = expression.exec(data);
  }
  return result;
}

function safeText(value: string | undefined, maximum: number): string | undefined {
  if (value === undefined) { return undefined; }
  const compact = value.replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
  return compact.length === 0 ? undefined : compact.substring(0, maximum);
}

/** Relay text is already normalized; preserve meaningful whitespace in deltas. */
function safeDelta(value: string | undefined, maximum: number): string | undefined {
  if (value === undefined || value.length === 0 || value.length > maximum) {
    return undefined;
  }
  let result = '';
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    if ((code >= 0 && code < 32 && code !== 9 && code !== 10 && code !== 13) || code === 127) {
      return undefined;
    }
    result += value.charAt(index);
  }
  return result;
}

function modelKind(value: string | undefined): ModelKind | undefined {
  return value === 'terra' || value === 'sol' || value === 'grok' ? value : undefined;
}

function reasoningEffort(value: string | undefined): ReasoningEffort | undefined {
  return value === 'medium' || value === 'high' || value === 'xhigh' ? value : undefined;
}

function safeCode(value: string | undefined): string | undefined {
  return value === undefined || !/^[A-Za-z0-9._-]+$/.test(value) ? undefined : value;
}
