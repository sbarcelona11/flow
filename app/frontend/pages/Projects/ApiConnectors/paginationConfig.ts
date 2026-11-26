export type PaginationKind = 'cursor' | 'page' | 'offset' | 'link_header';

/** The `pagination_config` the server stores. Keys are the server's, so a suggestion from the importer fits as it is. */
export type PaginationConfig = Record<string, unknown>;

export const PAGINATION_KINDS: { value: PaginationKind; label: string }[] = [
  { value: 'cursor', label: 'Cursor' },
  { value: 'page', label: 'Page number' },
  { value: 'offset', label: 'Offset and limit' },
  { value: 'link_header', label: 'Link header' },
];

export const MAX_PAGES = 50;
export const DEFAULT_MAX_PAGES = 10;

const KIND_KEYS: Record<PaginationKind, string[]> = {
  cursor: ['cursor_param', 'next_cursor_path'],
  page: ['page_param', 'start_page', 'size_param', 'size'],
  offset: ['offset_param', 'limit_param', 'limit'],
  link_header: [],
};

const COMMON_KEYS = ['items_path', 'max_pages'];

export const isPaginationKind = (value: unknown): value is PaginationKind =>
  PAGINATION_KINDS.some((kind) => kind.value === value);

export const paginationKindOf = (config: PaginationConfig | null | undefined): PaginationKind | null =>
  isPaginationKind(config?.kind) ? config.kind : null;

/** Changing the kind keeps what every kind shares and drops what only the old kind used. */
export function withPaginationKind(
  config: PaginationConfig | null,
  kind: PaginationKind | null,
): PaginationConfig | null {
  if (kind === null) return null;
  const kept = Object.fromEntries(Object.entries(config ?? {}).filter(([key]) => COMMON_KEYS.includes(key)));
  const same = paginationKindOf(config) === kind;
  const own = same
    ? Object.fromEntries(Object.entries(config ?? {}).filter(([key]) => KIND_KEYS[kind].includes(key)))
    : {};
  return { kind, ...kept, ...own };
}

/** An empty value removes the key: the server wants a key present only when it has a value. */
export function withPaginationValue(
  config: PaginationConfig,
  key: string,
  value: string | number | null,
): PaginationConfig {
  const next = { ...config };
  if (value === null || value === '') delete next[key];
  else next[key] = value;
  return next;
}

export const paginationSummary = (config: PaginationConfig | null | undefined): string => {
  const kind = paginationKindOf(config);
  return kind ? (PAGINATION_KINDS.find((candidate) => candidate.value === kind)?.label ?? kind) : 'None';
};
