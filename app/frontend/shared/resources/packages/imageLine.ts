import { plainLine } from 'shared/resources/connectors/reviewText';

export interface ResponseFileSummary {
  contentTypes: string[];
  maxBytes: number;
  aiGenerated: boolean;
}

const IMAGE_TYPE_LABELS: Record<string, string> = { 'image/png': 'PNG', 'image/jpeg': 'JPEG', 'image/webp': 'WebP' };

function joinWithOr(items: string[]) {
  if (items.length < 2) return items.join('');
  return `${items.slice(0, -1).join(', ')} or ${items[items.length - 1]}`;
}

/** What an operation that answers with an image says on a screen that asks for trust, from the server's summary. */
export function imageLine(file: ResponseFileSummary) {
  const types = joinWithOr(file.contentTypes.map((type) => IMAGE_TYPE_LABELS[type] ?? plainLine(type, 40)));
  const megabytes = Math.max(0.1, Math.round((file.maxBytes / (1024 * 1024)) * 10) / 10);
  return `Returns ${file.aiGenerated ? 'an AI-generated' : 'an'} image (${types}, up to ${megabytes} MB)`;
}
