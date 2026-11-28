import { ActionIcon, Button, TextInput } from '@mantine/core';
import { IconPlus, IconTrash } from '@tabler/icons-react';
import { useState } from 'react';

import { INPUT_STYLES } from './inputStyles';

interface Row {
  name: string;
  value: string;
}

interface Props {
  /** What a row is, lowercase: "input", "query parameter", "header". */
  noun: string;
  value: Record<string, unknown>;
  readOnly: boolean;
  max?: number;
  valuePlaceholder?: string;
  onChange: (next: Record<string, string>) => void;
}

const text = (value: unknown) =>
  typeof value === 'string' ? value : value && typeof value === 'object' ? JSON.stringify(value) : String(value ?? '');

const cap = (noun: string) => noun.charAt(0).toUpperCase() + noun.slice(1);

/** Name and value rows. A row without a name stays on screen but is not passed on. */
export function KeyValueRows({ noun, value, readOnly, max, valuePlaceholder, onChange }: Props) {
  const [rows, setRows] = useState<Row[]>(() => Object.entries(value).map(([name, v]) => ({ name, value: text(v) })));

  const commit = (next: Row[]) => {
    setRows(next);
    onChange(Object.fromEntries(next.filter((row) => row.name !== '').map((row) => [row.name, row.value])));
  };
  const edit = (index: number, patch: Partial<Row>) =>
    commit(rows.map((row, i) => (i === index ? { ...row, ...patch } : row)));

  return (
    <div>
      {rows.map((row, index) => (
        <div
          key={index}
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
            onChange={(e) => edit(index, { name: e.currentTarget.value })}
          />
          <TextInput
            aria-label={`${cap(noun)} value ${index + 1}`}
            placeholder={valuePlaceholder ?? 'value'}
            value={row.value}
            disabled={readOnly}
            styles={INPUT_STYLES}
            onChange={(e) => edit(index, { value: e.currentTarget.value })}
          />
          {!readOnly && (
            <ActionIcon
              variant="subtle"
              color="gray"
              aria-label={`Remove ${noun} ${index + 1}`}
              onClick={() => commit(rows.filter((_, i) => i !== index))}
            >
              <IconTrash size={14} aria-hidden />
            </ActionIcon>
          )}
        </div>
      ))}
      {!readOnly && (
        <Button
          size="compact-xs"
          variant="subtle"
          leftSection={<IconPlus size={12} aria-hidden />}
          disabled={max !== undefined && rows.length >= max}
          onClick={() => setRows([...rows, { name: '', value: '' }])}
        >
          {`Add ${noun}`}
        </Button>
      )}
    </div>
  );
}
