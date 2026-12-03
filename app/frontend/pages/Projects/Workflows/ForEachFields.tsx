import { NumberInput, Select, TextInput } from '@mantine/core';
import { useState } from 'react';

import type { RunnableWorkflow, Step } from '@/types/generated';

import { FOR_EACH_DEFAULT_ITEMS, forEachEstimateLine } from 'shared/lib/forEachEstimate';
import { plainLine } from 'shared/resources/connectors/reviewText';

import { FOR_EACH_DEFAULT_PARALLEL, FOR_EACH_MAX_ITEMS, FOR_EACH_MAX_PARALLEL } from './builderDraft';
import classes from './BuilderPage.module.css';
import type { StartOutput } from './canvas/useStartOutputs';
import type { WorkflowIssue } from './dataFlow';
import { INPUT_STYLES } from './inputStyles';
import { IssueList } from './IssueList';
import { sourceGroups } from './portBindings';

export type ForEach = NonNullable<Step['kindConfig']['forEach']>;
type Items = ForEach['items'];

const ON_FAILURE = [
  { value: 'continue', label: 'Keep going' },
  { value: 'fail_fast', label: 'Stop the rest' },
];

const outputValue = (step: number | string, file: string) => `out:${step}:${file}`;
const contextValue = (key: string) => `ctx:${key}`;

function selected(items: Items | undefined): string | null {
  if (items?.output) return outputValue(items.output.step, items.output.file);
  if (items?.context) return contextValue(items.context);
  return null;
}

export interface ListFile {
  stepName: string;
  file: string;
  ref: number | string;
}

interface ItemsSelectProps {
  items: Items | undefined;
  /** The files earlier steps hand on; only the JSON ones can hold a list. */
  files: ListFile[];
  startOutputs: StartOutput[];
  readOnly: boolean;
  onChange: (items: Items) => void;
}

/** The "Items" picker: a JSON file from an earlier step, or a list from the start. The Make loop dialog uses it too. */
export function ForEachItemsSelect({ items, files, startOutputs, readOnly, onChange }: ItemsSelectProps) {
  const lists = files.filter((option) => option.file.toLowerCase().endsWith('.json'));
  const contexts = startOutputs.filter((output) => output.type?.startsWith('list<'));
  const current = selected(items);
  const known =
    lists.some((option) => outputValue(option.ref, option.file) === current) ||
    contexts.some((output) => contextValue(output.key) === current);

  const data = [
    ...sourceGroups(
      lists.map((option) => ({
        value: outputValue(option.ref, option.file),
        label: `${plainLine(option.stepName, 80)}: ${plainLine(option.file, 60)}`,
      })),
      contexts.map((output) => ({
        value: contextValue(output.key),
        label: `Start: ${plainLine(output.label, 80)}`,
      })),
    ),
    ...(current && !known
      ? [
          {
            group: 'Not available',
            items: [{ value: current, label: `${plainLine(items?.output?.file ?? current, 80)} (not available)` }],
          },
        ]
      : []),
  ];

  return (
    <Select
      label="Items"
      description="The list to repeat over: a JSON file from an earlier step, or a list from the start."
      placeholder="Not connected"
      data={data}
      value={current}
      disabled={readOnly}
      clearable
      comboboxProps={{ withinPortal: true }}
      nothingFoundMessage="No earlier step has a list to repeat over"
      styles={INPUT_STYLES}
      onChange={(value) => {
        if (value === null) return onChange({});
        const start = contexts.find((output) => contextValue(output.key) === value);
        if (start) return onChange({ context: start.key });
        const option = lists.find((file) => outputValue(file.ref, file.file) === value);
        if (option) onChange({ output: { step: option.ref, file: option.file } });
      }}
    />
  );
}

interface Props {
  forEach: ForEach;
  /** The files earlier steps hand on; only the JSON ones can hold a list. */
  files: ListFile[];
  startOutputs: StartOutput[];
  body: RunnableWorkflow | undefined;
  issues: WorkflowIssue[];
  readOnly: boolean;
  onChange: (next: ForEach) => void;
}

/** The settings of a For each node: the list it repeats over and the limits that keep a run small. */
export function ForEachFields({ forEach, files, startOutputs, body, issues, readOnly, onChange }: Props) {
  const [typed, setTyped] = useState<Partial<Record<'maxItems' | 'maxParallel', string | number>>>({});
  const set = (patch: Partial<ForEach>) => onChange({ ...forEach, ...patch });
  const setLimit = (name: 'maxItems' | 'maxParallel', max: number) => (value: string | number) => {
    setTyped((now) => ({ ...now, [name]: value }));
    if (typeof value !== 'number' || !Number.isInteger(value) || value < 1 || value > max) return;
    set({ [name]: value });
  };
  const settleLimit = (name: 'maxItems' | 'maxParallel') => () =>
    setTyped((now) => Object.fromEntries(Object.entries(now).filter(([key]) => key !== name)));

  const maxItems = forEach.maxItems ?? FOR_EACH_DEFAULT_ITEMS;
  const mine = issues.filter((issue) => issue.field.startsWith('for_each'));

  return (
    <div style={{ marginBottom: 12 }}>
      <ForEachItemsSelect
        items={forEach.items}
        files={files}
        startOutputs={startOutputs}
        readOnly={readOnly}
        onChange={(items) => set({ items })}
      />
      <TextInput
        mt={8}
        label="Key"
        description="A field that names each item, like id. Leave empty to use the position."
        value={forEach.itemKey ?? ''}
        disabled={readOnly}
        styles={INPUT_STYLES}
        onChange={(event) => {
          const text = event.currentTarget.value;
          const rest = Object.fromEntries(Object.entries(forEach).filter(([name]) => name !== 'itemKey')) as ForEach;
          onChange(text === '' ? rest : { ...rest, itemKey: text });
        }}
      />
      <NumberInput
        mt={8}
        label="Max items"
        description={`From 1 to ${FOR_EACH_MAX_ITEMS}. A longer list stops the step before any item starts.`}
        value={typed.maxItems ?? maxItems}
        min={1}
        max={FOR_EACH_MAX_ITEMS}
        allowDecimal={false}
        allowNegative={false}
        clampBehavior="none"
        disabled={readOnly}
        styles={INPUT_STYLES}
        onChange={setLimit('maxItems', FOR_EACH_MAX_ITEMS)}
        onBlur={settleLimit('maxItems')}
      />
      <NumberInput
        mt={8}
        label="Run at once"
        description={`From 1 to ${FOR_EACH_MAX_PARALLEL}. How many items run at the same time.`}
        value={typed.maxParallel ?? forEach.maxParallel ?? FOR_EACH_DEFAULT_PARALLEL}
        min={1}
        max={FOR_EACH_MAX_PARALLEL}
        allowDecimal={false}
        allowNegative={false}
        clampBehavior="none"
        disabled={readOnly}
        styles={INPUT_STYLES}
        onChange={setLimit('maxParallel', FOR_EACH_MAX_PARALLEL)}
        onBlur={settleLimit('maxParallel')}
      />
      <Select
        mt={8}
        label="If an item fails"
        data={ON_FAILURE}
        value={forEach.onItemFailure ?? 'continue'}
        allowDeselect={false}
        disabled={readOnly}
        comboboxProps={{ withinPortal: true }}
        styles={INPUT_STYLES}
        onChange={(value) => value && set({ onItemFailure: value as ForEach['onItemFailure'] })}
      />
      <IssueList issues={mine} fixLabel={() => null} onFix={() => undefined} label="Problems with For each" />
      {body && <div className={classes.consequence}>{forEachEstimateLine(maxItems, body.estimate, 'node')}</div>}
      <div className={classes.consequence}>
        The workflow runs once for each item and gets it as its item input. The rest of its inputs are the same for
        every item.
      </div>
    </div>
  );
}
