import { SearchSource } from '../../domain/chat/ChatEntities';
import { normalizeSearchSources } from '../../domain/chat/SearchSourcePolicy';

/** Presentation-safe source fields consumed by the standalone ArkUI component. */
export interface SearchSourceDisplayItem {
  id: string;
  title: string;
  domain: string;
  url: string;
  citationStart?: number;
  citationEnd?: number;
}

/**
 * Source rows may come from a live decoder or a later repository read. Apply
 * safety and URL de-duplication at this final boundary as well as decoding.
 */
export function searchSourceDisplayItems(sources: Array<SearchSource>): Array<SearchSourceDisplayItem> {
  const normalized = normalizeSearchSources(sources);
  const result: Array<SearchSourceDisplayItem> = [];
  for (let index = 0; index < normalized.length; index += 1) {
    const source = normalized[index];
    const item: SearchSourceDisplayItem = {
      id: source.id,
      title: source.title,
      domain: source.domain,
      url: source.url
    };
    if (source.citationStart !== undefined && source.citationEnd !== undefined) {
      item.citationStart = source.citationStart;
      item.citationEnd = source.citationEnd;
    }
    result.push(item);
  }
  return result;
}

export function searchSourceSummary(sources: Array<SearchSource>): string {
  const count = searchSourceDisplayItems(sources).length;
  return count === 0 ? '无可打开来源' : '来源 (' + count.toString() + ')';
}
