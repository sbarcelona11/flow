import { ActionIcon, Button, Checkbox, NumberInput, Select, Switch, TextInput } from '@mantine/core';
import { IconPlus, IconTrash } from '@tabler/icons-react';

import { RUN_INPUT_TYPE_LABELS, type RunInput, toLocalInput, withBrowserOffset } from 'shared/lib/runInputs';

interface Props {
  inputs: RunInput[];
  readOnly: boolean;
  onChange: (next: RunInput[]) => void;
}

const TYPE_OPTIONS = (Object.keys(RUN_INPUT_TYPE_LABELS) as RunInput['type'][]).map((value) => ({
  value,
  label: RUN_INPUT_TYPE_LABELS[value],
}));

export function RunInputsEditor({ inputs, readOnly, onChange }: Props) {
  const update = (index: number, patch: Partial<RunInput>) =>
    onChange(inputs.map((input, i) => (i === index ? { ...input, ...patch } : input)));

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
            size="xs"
            value={input.name}
            disabled={readOnly}
            onChange={(e) => update(index, { name: e.currentTarget.value })}
          />
          <TextInput
            label="Label"
            size="xs"
            value={input.label}
            disabled={readOnly}
            onChange={(e) => update(index, { label: e.currentTarget.value })}
          />
          <Select
            label="Type"
            size="xs"
            data={TYPE_OPTIONS}
            value={input.type}
            allowDeselect={false}
            disabled={readOnly}
            onChange={(value) => value && update(index, { type: value as RunInput['type'] })}
          />
          <DefaultField input={input} readOnly={readOnly} onChange={(value) => setDefault(index, value)} />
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
          onClick={() => onChange([...inputs, { name: '', label: '', type: 'aixle/string@1', required: false }])}
        >
          Add input
        </Button>
      )}
    </div>
  );
}

function DefaultField({
  input,
  readOnly,
  onChange,
}: {
  input: RunInput;
  readOnly: boolean;
  onChange: (value: string | number | boolean | null) => void;
}) {
  if (input.type === 'aixle/number@1' || input.type === 'aixle/integer@1') {
    return (
      <NumberInput
        label="Default"
        size="xs"
        allowDecimal={input.type === 'aixle/number@1'}
        value={typeof input.default === 'number' ? input.default : ''}
        disabled={readOnly}
        onChange={(value) => onChange(value === '' ? null : Number(value))}
      />
    );
  }
  if (input.type === 'aixle/boolean@1') {
    return (
      <Switch
        label="Default"
        size="xs"
        checked={input.default === true}
        disabled={readOnly}
        onChange={(e) => onChange(e.currentTarget.checked ? true : null)}
      />
    );
  }
  const datetime = input.type === 'aixle/datetime@1';
  const text = typeof input.default === 'string' ? input.default : '';
  return (
    <TextInput
      label="Default"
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
