import { ActionIcon, Button, Checkbox, NumberInput, Select, Textarea, TextInput } from '@mantine/core';
import { IconPlus, IconTrash } from '@tabler/icons-react';
import { useState } from 'react';

import {
  MAX_RUN_INPUTS,
  RECORD_HELP,
  RUN_INPUT_TYPE_LABELS,
  type RunInput,
  toLocalInput,
  withBrowserOffset,
} from 'shared/lib/runInputs';

interface Props {
  inputs: RunInput[];
  readOnly: boolean;
  onChange: (next: RunInput[]) => void;
}

const BOOLEAN_DEFAULTS = [
  { value: 'none', label: 'No default' },
  { value: 'true', label: 'Yes' },
  { value: 'false', label: 'No' },
];

const TYPE_OPTIONS = (Object.keys(RUN_INPUT_TYPE_LABELS) as RunInput['type'][]).map((value) => ({
  value,
  label: RUN_INPUT_TYPE_LABELS[value],
}));

export function RunInputsEditor({ inputs, readOnly, onChange }: Props) {
  const update = (index: number, patch: Partial<RunInput>) =>
    onChange(inputs.map((input, i) => (i === index ? { ...input, ...patch } : input)));

  const changeType = (index: number, type: RunInput['type']) => {
    if (type === inputs[index].type) return;
    const rest = { ...inputs[index], type };
    delete rest.default;
    onChange(inputs.map((input, i) => (i === index ? rest : input)));
  };

  const setDefault = (index: number, value: string | number | boolean | null) => {
    const rest = { ...inputs[index] };
    delete rest.default;
    onChange(
      inputs.map((input, i) =>
        i === index ? (value === null || value === '' ? rest : { ...rest, default: value }) : input,
      ),
    );
  };

  return (
    <div>
      {inputs.map((input, index) => (
        <div
          key={index}
          style={{
            display: 'grid',
            gridTemplateColumns: '1fr 1fr 1fr 1fr auto',
            gap: 8,
            alignItems: 'end',
            marginBottom: 10,
          }}
        >
          <TextInput
            label="Name"
            aria-label={`Name of input ${index + 1}`}
            size="xs"
            value={input.name}
            disabled={readOnly}
            onChange={(e) => update(index, { name: e.currentTarget.value })}
          />
          <TextInput
            label="Label"
            aria-label={`Label of input ${index + 1}`}
            size="xs"
            value={input.label}
            disabled={readOnly}
            onChange={(e) => update(index, { label: e.currentTarget.value })}
          />
          <Select
            label="Type"
            aria-label={`Type of input ${index + 1}`}
            size="xs"
            data={TYPE_OPTIONS}
            value={input.type}
            allowDeselect={false}
            disabled={readOnly}
            onChange={(value) => value && changeType(index, value as RunInput['type'])}
          />
          <DefaultField
            key={input.type}
            index={index}
            input={input}
            readOnly={readOnly}
            onChange={(value) => setDefault(index, value)}
          />
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', paddingBottom: 4 }}>
            <Checkbox
              label="Required"
              size="xs"
              checked={input.required}
              disabled={readOnly}
              onChange={(e) => update(index, { required: e.currentTarget.checked })}
            />
            {!readOnly && (
              <ActionIcon
                variant="subtle"
                color="red"
                aria-label={`Remove input ${input.label || input.name}`}
                onClick={() => onChange(inputs.filter((_, i) => i !== index))}
              >
                <IconTrash size={14} />
              </ActionIcon>
            )}
          </div>
        </div>
      ))}
      {!readOnly && (
        <Button
          size="xs"
          variant="light"
          leftSection={<IconPlus size={14} />}
          disabled={inputs.length >= MAX_RUN_INPUTS}
          onClick={() => onChange([...inputs, { name: '', label: '', type: 'aixle/string@1', required: false }])}
        >
          Add input
        </Button>
      )}
    </div>
  );
}

function DefaultField({
  index,
  input,
  readOnly,
  onChange,
}: {
  index: number;
  input: RunInput;
  readOnly: boolean;
  onChange: (value: string | number | boolean | null) => void;
}) {
  const label = `Default of input ${index + 1}`;
  const [typed, setTyped] = useState(typeof input.default === 'number' ? String(input.default) : '');
  const typedNumber = typed.trim() === '' ? NaN : Number(typed);
  const inSync = typeof input.default === 'number' ? typedNumber === input.default : Number.isNaN(typedNumber);
  const shown = inSync ? typed : typeof input.default === 'number' ? String(input.default) : '';

  if (input.type === 'aixle/number@1' || input.type === 'aixle/integer@1') {
    return (
      <NumberInput
        label="Default"
        aria-label={label}
        size="xs"
        allowDecimal={input.type === 'aixle/number@1'}
        value={shown}
        disabled={readOnly}
        onChange={(value) => {
          const raw = value === '' ? '' : String(value);
          setTyped(raw);
          const parsed = raw.trim() === '' ? NaN : Number(raw);
          onChange(Number.isFinite(parsed) ? parsed : null);
        }}
      />
    );
  }
  if (input.type === 'aixle/boolean@1') {
    return (
      <Select
        label="Default"
        aria-label={label}
        size="xs"
        data={BOOLEAN_DEFAULTS}
        value={input.default === true ? 'true' : input.default === false ? 'false' : 'none'}
        allowDeselect={false}
        disabled={readOnly}
        onChange={(value) => onChange(value === 'true' ? true : value === 'false' ? false : null)}
      />
    );
  }
  if (input.type === 'aixle/record@1') {
    return (
      <Textarea
        label="Default"
        aria-label={label}
        description={RECORD_HELP}
        size="xs"
        autosize
        minRows={1}
        maxRows={6}
        spellCheck={false}
        styles={{ input: { fontFamily: 'var(--mantine-font-family-monospace)' } }}
        value={typeof input.default === 'string' ? input.default : input.default ? JSON.stringify(input.default) : ''}
        disabled={readOnly}
        onChange={(e) => onChange(e.currentTarget.value)}
      />
    );
  }
  const datetime = input.type === 'aixle/datetime@1';
  const text = typeof input.default === 'string' ? input.default : '';
  return (
    <TextInput
      label="Default"
      aria-label={label}
      size="xs"
      type={input.type === 'aixle/date@1' ? 'date' : datetime ? 'datetime-local' : 'text'}
      value={datetime ? toLocalInput(text) : text}
      disabled={readOnly}
      onChange={(e) => {
        const value = e.currentTarget.value;
        onChange(datetime && value ? withBrowserOffset(value) : value);
      }}
    />
  );
}
