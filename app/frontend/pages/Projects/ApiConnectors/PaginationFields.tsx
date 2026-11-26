import { NumberInput, Select, Stack, Text, TextInput } from '@mantine/core';

import {
  DEFAULT_MAX_PAGES,
  isPaginationKind,
  MAX_PAGES,
  PAGINATION_KINDS,
  type PaginationConfig,
  paginationKindOf,
  withPaginationKind,
  withPaginationValue,
} from './paginationConfig';

const NONE = 'none';

interface PaginationFieldsProps {
  value: PaginationConfig | null;
  onChange: (value: PaginationConfig | null) => void;
  /** Names the group when several operations show their fields at once. */
  scope?: string;
  disabled?: boolean;
  error?: string;
  /** Leaves out the explanation under the kind picker, for a list of operations. */
  compact?: boolean;
}

const textOf = (value: unknown): string => (typeof value === 'string' ? value : '');
const numberOf = (value: unknown): number | string => (typeof value === 'number' ? value : '');

/** How a read operation walks the pages of a list. Only a read can paginate; the caller decides when to show this. */
export function PaginationFields({ value, onChange, scope, disabled, error, compact }: PaginationFieldsProps) {
  const kind = paginationKindOf(value);
  const config = value ?? {};

  const text = (key: string, label: string, description?: string, placeholder?: string) => (
    <TextInput
      label={label}
      description={description}
      placeholder={placeholder}
      value={textOf(config[key])}
      onChange={(e) => onChange(withPaginationValue(config, key, e.currentTarget.value.trim()))}
      disabled={disabled}
    />
  );

  const number = (key: string, label: string, max: number, placeholder?: string) => (
    <NumberInput
      label={label}
      placeholder={placeholder}
      min={1}
      max={max}
      allowDecimal={false}
      allowNegative={false}
      value={numberOf(config[key])}
      onChange={(next) => onChange(withPaginationValue(config, key, next === '' ? null : Number(next)))}
      disabled={disabled}
    />
  );

  return (
    <Stack gap="xs" role="group" aria-label={scope ? `Pagination for ${scope}` : 'Pagination'}>
      <Select
        label="Pagination"
        description={
          compact
            ? undefined
            : 'How to ask for the next page of a list. Leave it off when the operation returns everything at once.'
        }
        data={[{ value: NONE, label: 'None' }, ...PAGINATION_KINDS]}
        value={kind ?? NONE}
        onChange={(next) => onChange(withPaginationKind(config, next && isPaginationKind(next) ? next : null))}
        allowDeselect={false}
        disabled={disabled}
        error={error}
      />
      {kind === 'cursor' && (
        <>
          {text('cursor_param', 'Cursor parameter', 'The query parameter that takes the cursor.', 'cursor')}
          {text('next_cursor_path', 'Next cursor path', 'Where the response holds the next cursor.', 'meta.next')}
        </>
      )}
      {kind === 'page' && (
        <>
          {text('page_param', 'Page parameter', 'The query parameter that takes the page number.', 'page')}
          <Select
            label="First page"
            data={[
              { value: '1', label: '1' },
              { value: '0', label: '0' },
            ]}
            value={String(config.start_page ?? 1)}
            onChange={(next) => onChange(withPaginationValue(config, 'start_page', next === '0' ? 0 : null))}
            allowDeselect={false}
            disabled={disabled}
          />
          {text('size_param', 'Page size parameter', 'Set it together with the page size.', 'per_page')}
          {number('size', 'Page size', 1000, '100')}
        </>
      )}
      {kind === 'offset' && (
        <>
          {text('offset_param', 'Offset parameter', undefined, 'offset')}
          {text('limit_param', 'Limit parameter', undefined, 'limit')}
          {number('limit', 'Limit', 1000, '100')}
        </>
      )}
      {kind === 'link_header' && (
        <Text fz={12} c="dimmed">
          Follows the next link in the response&apos;s Link header, on the same host.
        </Text>
      )}
      {kind !== null && (
        <>
          {text(
            'items_path',
            'Items path',
            'Where the list is in the response. Leave it empty when the response is the list.',
            'data',
          )}
          {number('max_pages', 'Maximum pages', MAX_PAGES, String(DEFAULT_MAX_PAGES))}
        </>
      )}
    </Stack>
  );
}
