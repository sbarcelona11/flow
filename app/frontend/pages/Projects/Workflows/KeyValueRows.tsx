import { ActionIcon, Button, Text, TextInput } from '@mantine/core';
import { IconPlus, IconTrash } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import { INPUT_STYLES } from './inputStyles';

interface Row {
  id: number;
  name: string;
  /** What the field shows. */
  value: string;
  /** The saved value was not a string: it is passed on as saved until edited, then as JSON when the text parses. */
  wasNonString?: boolean;
  original?: unknown;
  edited?: boolean;
}

interface Props {
  /** What a row is, lowercase: "input", "query parameter", "header". */
  noun: string;
  value: Record<string, unknown>;
  readOnly: boolean;
  max?: number;
  valuePlaceholder?: string;
  onChange: (next: Record<string, unknown>) => void;
}

const text = (value: unknown) =>
  typeof value === 'string' ? value : value && typeof value === 'object' ? JSON.stringify(value) : String(value ?? '');

const cap = (noun: string) => noun.charAt(0).toUpperCase() + noun.slice(1);

/** An edited non-string value goes back as JSON when it parses, as the typed text otherwise. */
const reparsed = (typed: string): unknown => {
  try {
    return JSON.parse(typed);
  } catch {
    return typed;
  }
};

const valueOf = (row: Row): unknown => {
  if (!row.wasNonString) return row.value;
  if (!row.edited) return row.original;
  return row.value === '' ? '' : reparsed(row.value);
};

const emitted = (rows: Row[]): Record<string, unknown> =>
  Object.fromEntries(rows.filter((row) => row.name !== '').map((row) => [row.name, valueOf(row)]));

/**
 * Name and value rows. A row without a name stays on screen but is not passed on; a saved value that is not
 * a string is passed on as it was until that row's value is edited.
 */
export function KeyValueRows({ noun, value, readOnly, max, valuePlaceholder, onChange }: Props) {
  const nextId = useRef(0);
  const seed = (source: Record<string, unknown>): Row[] =>
    Object.entries(source).map(([name, v]) => ({
      id: nextId.current++,
      name,
      value: text(v),
      ...(typeof v === 'string' ? {} : { wasNonString: true, original: v }),
    }));

  const [rows, setRows] = useState<Row[]>(() => seed(value));
  const seen = useRef(JSON.stringify(value));

  useEffect(() => {
    const json = JSON.stringify(value);
    if (json === seen.current) return;
    seen.current = json;
    if (json !== JSON.stringify(emitted(rows))) setRows(seed(value));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [value]);

  const commit = (next: Row[]) => {
    setRows(next);
    const out = emitted(next);
    seen.current = JSON.stringify(out);
    onChange(out);
  };
  const editName = (id: number, name: string) => commit(rows.map((row) => (row.id === id ? { ...row, name } : row)));
  const editValue = (id: number, typed: string) =>
    commit(rows.map((row) => (row.id === id ? { ...row, value: typed, edited: true } : row)));

  const names = rows.map((row) => row.name).filter((name) => name !== '');
  const duplicated = new Set(names).size !== names.length;

  return (
    <div>
      {rows.map((row, index) => (
        <div
          key={row.id}
          style={{
            display: 'grid',
            gridTemplateColumns: '1fr 1.6fr auto',
            gap: 6,
            marginBottom: 6,
            alignItems: 'center',
          }}
        >
          <TextInput
            aria-label={`${cap(noun)} name ${index + 1}`}
            placeholder="name"
            value={row.name}
            disabled={readOnly}
            styles={INPUT_STYLES}
            onChange={(e) => editName(row.id, e.currentTarget.value)}
          />
          <TextInput
            aria-label={`${cap(noun)} value ${index + 1}`}
            placeholder={valuePlaceholder ?? 'value'}
            value={row.value}
            disabled={readOnly}
            styles={INPUT_STYLES}
            onChange={(e) => editValue(row.id, e.currentTarget.value)}
          />
          {!readOnly && (
            <ActionIcon
              variant="subtle"
              color="gray"
              aria-label={`Remove ${noun} ${index + 1}`}
              onClick={() => commit(rows.filter((r) => r.id !== row.id))}
            >
              <IconTrash size={14} aria-hidden />
            </ActionIcon>
          )}
        </div>
      ))}
      {duplicated && (
        <Text size="xs" c="red" role="alert">
          {`Each ${noun} needs its own name.`}
        </Text>
      )}
      {!readOnly && (
        <Button
          size="compact-xs"
          variant="subtle"
          leftSection={<IconPlus size={12} aria-hidden />}
          disabled={max !== undefined && rows.length >= max}
          onClick={() => setRows([...rows, { id: nextId.current++, name: '', value: '' }])}
        >
          {`Add ${noun}`}
        </Button>
      )}
    </div>
  );
}
