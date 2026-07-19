import { SearchSource } from './ChatEntities';
import { normalizeOpenableUrl } from '../url/UrlPolicy';

/**
 * One typed owner for citation source safety. API decoding and UI presentation
 * both use these functions so an unsafe or duplicated URL cannot reappear at
 * a later layer through a persisted row.
 */
export interface SearchSourceCandidate {
  url: string;
  title?: string;
  citationStart?: number;
  citationEnd?: number;
}

export function normalizeSearchSource(
  id: string,
  messageId: string,
  candidate: SearchSourceCandidate
): SearchSource | undefined {
  const url = normalizeOpenableUrl(candidate.url);
  if (!url.valid) {
    return undefined;
  }
  const domain = sourceDomain(url.value);
  const source: SearchSource = {
    id: id,
    messageId: messageId,
    title: sourceTitle(candidate.title, domain),
    url: url.value,
    domain: domain
  };
  if (hasCitationRange(candidate.citationStart, candidate.citationEnd)) {
    source.citationStart = Math.floor(candidate.citationStart!);
    source.citationEnd = Math.floor(candidate.citationEnd!);
  }
  return source;
}

/** Repairs persisted source records before rendering without retaining unsafe URLs. */
export function normalizeSearchSources(sources: Array<SearchSource>): Array<SearchSource> {
  const result: Array<SearchSource> = [];
  const indexes: Map<string, number> = new Map<string, number>();
  for (let index = 0; index < sources.length; index += 1) {
    const source = sources[index];
    const normalized = normalizeSearchSource(source.id, source.messageId, {
      url: source.url,
      title: source.title,
      citationStart: source.citationStart,
      citationEnd: source.citationEnd
    });
    if (normalized === undefined) {
      continue;
    }
    const existingIndex = indexes.get(normalized.url);
    if (existingIndex === undefined) {
      indexes.set(normalized.url, result.length);
      result.push(normalized);
      continue;
    }
    const existing = result[existingIndex];
    if (existing.citationStart === undefined && normalized.citationStart !== undefined) {
      result[existingIndex] = {
        id: existing.id,
        messageId: existing.messageId,
        title: existing.title,
        url: existing.url,
        domain: existing.domain,
        citationStart: normalized.citationStart,
        citationEnd: normalized.citationEnd
      };
    }
  }
  return result;
}

export function sourceDomain(url: string): string {
  const matched = /^https?:\/\/([^\/?#:]+|\[[^\]]+\])(?::\d+)?(?:\/|$)/.exec(url);
  return matched === null ? '' : matched[1];
}

function sourceTitle(value: string | undefined, fallback: string): string {
  if (value === undefined) {
    return fallback;
  }
  const compact = value.replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
  return compact.length === 0 ? fallback : compact.substring(0, 200);
}

function hasCitationRange(start: number | undefined, end: number | undefined): boolean {
  return start !== undefined && end !== undefined && Number.isFinite(start) && Number.isFinite(end) && start >= 0 && end >= start;
}
