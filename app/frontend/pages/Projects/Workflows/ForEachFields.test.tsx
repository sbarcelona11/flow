import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import { buildRunnableWorkflow } from 'test/factories/runnableWorkflow';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { newForEachStep } from './builderDraft';
import { ForEachFields, type ForEach } from './ForEachFields';

const files = [
  { stepName: 'List the clients', file: 'clients.json', ref: 5 },
  { stepName: 'List the clients', file: 'notes.md', ref: 5 },
];
const startOutputs = [
  { key: 'input.clients', type: 'list<aixle/record@1>', label: 'Clients', triggers: ['webhook'] },
  { key: 'input.region', type: 'aixle/string@1', label: 'Region', triggers: ['manual'] },
];

function Harness({ onChange, readOnly = false }: { onChange: (next: ForEach) => void; readOnly?: boolean }) {
  const [forEach, setForEach] = useState<ForEach>(newForEachStep([]).kindConfig.forEach as ForEach);
  return (
    <ForEachFields
      forEach={forEach}
      files={files}
      startOutputs={startOutputs}
      body={buildRunnableWorkflow({ estimate: { cents: 40, agents: false } })}
      issues={[]}
      readOnly={readOnly}
      onChange={(next) => {
        onChange(next);
        setForEach(next);
      }}
    />
  );
}

const last = (onChange: ReturnType<typeof vi.fn>) => onChange.mock.calls.at(-1)?.[0];

describe('Projects/Workflows/ForEachFields', () => {
  it('sets the For each limits with their defaults', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);

    expect(screen.getByRole('textbox', { name: 'Key' })).toHaveAccessibleDescription(
      'A field that names each item, like id. Leave empty to use the position.',
    );
    expect(screen.getByRole('textbox', { name: 'Max items' })).toHaveValue('25');
    expect(screen.getByRole('textbox', { name: 'Run at once' })).toHaveValue('3');
    expect(screen.getByRole('combobox', { name: 'If an item fails' })).toHaveValue('Keep going');
    expect(screen.getByText('Up to 25 items × about $0.40 each')).toBeInTheDocument();

    await userEvent.clear(screen.getByRole('textbox', { name: 'Max items' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Max items' }), '10');
    expect(last(onChange)).toMatchObject({ maxItems: 10, maxParallel: 3 });
    expect(screen.getByText('Up to 10 items × about $0.40 each')).toBeInTheDocument();

    await userEvent.clear(screen.getByRole('textbox', { name: 'Run at once' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Run at once' }), '2');
    expect(last(onChange)).toMatchObject({ maxItems: 10, maxParallel: 2 });

    await userEvent.clear(screen.getByRole('textbox', { name: 'Max items' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Max items' }), '101');
    expect(last(onChange).maxItems).toBe(10);

    // A box cleared to retype a value stays empty, and an out-of-range number stays as typed, until the box loses focus.
    expect(screen.getByRole('textbox', { name: 'Max items' })).toHaveValue('101');
    await userEvent.tab();
    expect(screen.getByRole('textbox', { name: 'Max items' })).toHaveValue('10');
    await userEvent.clear(screen.getByRole('textbox', { name: 'Run at once' }));
    expect(screen.getByRole('textbox', { name: 'Run at once' })).toHaveValue('');
    await userEvent.tab();
    expect(screen.getByRole('textbox', { name: 'Run at once' })).toHaveValue('2');
    expect(last(onChange).maxParallel).toBe(2);

    await userEvent.click(screen.getByRole('combobox', { name: 'If an item fails' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Stop the rest' }));
    expect(last(onChange)).toMatchObject({ onItemFailure: 'fail_fast' });

    await userEvent.type(screen.getByRole('textbox', { name: 'Key' }), 'id');
    expect(last(onChange).itemKey).toBe('id');
    await userEvent.clear(screen.getByRole('textbox', { name: 'Key' }));
    expect(last(onChange)).not.toHaveProperty('itemKey');
  });

  it('offers only lists as the items and stores the pick', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);

    await userEvent.click(screen.getByRole('combobox', { name: 'Items' }));
    expect(await screen.findByRole('option', { name: 'List the clients: clients.json' })).toBeInTheDocument();
    expect(screen.getByRole('option', { name: 'Start: Clients' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: /notes.md/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('option', { name: /Region/ })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('option', { name: 'List the clients: clients.json' }));
    expect(last(onChange).items).toEqual({ output: { step: 5, file: 'clients.json' } });

    await userEvent.click(screen.getByRole('combobox', { name: 'Items' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Start: Clients' }));
    expect(last(onChange).items).toEqual({ context: 'input.clients' });
  });

  it('shows the defaults for limits the step does not carry', () => {
    renderPage(
      <ForEachFields
        forEach={{ items: {} }}
        files={[]}
        startOutputs={[]}
        body={undefined}
        issues={[]}
        readOnly={false}
        onChange={vi.fn()}
      />,
    );

    expect(screen.getByRole('textbox', { name: 'Max items' })).toHaveValue('25');
    expect(screen.getByRole('textbox', { name: 'Run at once' })).toHaveValue('3');
  });

  it('changes nothing when it is read only', () => {
    renderPage(<Harness onChange={vi.fn()} readOnly />);

    expect(screen.getByRole('textbox', { name: 'Max items' })).toBeDisabled();
    expect(screen.getByRole('combobox', { name: 'Items' })).toBeDisabled();
  });
});
