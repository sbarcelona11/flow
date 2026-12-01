import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent } from 'test/renderPage';

import type { RunInput } from 'shared/lib/runInputs';

import { RunInputsEditor } from './RunInputsEditor';

function Harness({
  initial = [],
  readOnly = false,
  onChange,
}: {
  initial?: RunInput[];
  readOnly?: boolean;
  onChange: (next: RunInput[]) => void;
}) {
  const [inputs, setInputs] = useState(initial);
  return (
    <RunInputsEditor
      inputs={inputs}
      readOnly={readOnly}
      onChange={(next) => {
        setInputs(next);
        onChange(next);
      }}
    />
  );
}

describe('Projects/Workflows/RunInputsEditor', () => {
  it('adds a date input that is required', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'Add input' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Name of input 1' }), 'since');
    await userEvent.type(screen.getByRole('textbox', { name: 'Label of input 1' }), 'Since');
    await userEvent.click(screen.getByRole('combobox', { name: 'Type of input 1' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Date' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Required' }));

    expect(onChange).toHaveBeenLastCalledWith([
      { name: 'since', label: 'Since', type: 'aixle/date@1', required: true },
    ]);
  });

  it('offers the record type', async () => {
    const onChange = vi.fn();
    renderPage(
      <Harness
        initial={[{ name: 'org', label: 'Org', type: 'aixle/string@1', required: false }]}
        onChange={onChange}
      />,
    );

    await userEvent.click(screen.getByRole('combobox', { name: 'Type of input 1' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Record (JSON object)' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Default of input 1' }), 'x');

    expect(onChange).toHaveBeenLastCalledWith([
      { name: 'org', label: 'Org', type: 'aixle/record@1', required: false, default: 'x' },
    ]);
  });

  it('writes a default and removes a row', async () => {
    const onChange = vi.fn();
    renderPage(
      <Harness
        initial={[{ name: 'region', label: 'Region', type: 'aixle/string@1', required: false }]}
        onChange={onChange}
      />,
    );

    await userEvent.type(screen.getByRole('textbox', { name: 'Default of input 1' }), 'EU');
    expect(onChange).toHaveBeenLastCalledWith([
      { name: 'region', label: 'Region', type: 'aixle/string@1', required: false, default: 'EU' },
    ]);

    await userEvent.click(screen.getByRole('button', { name: 'Remove input Region' }));
    expect(onChange).toHaveBeenLastCalledWith([]);
  });

  it('is read only when the workflow is', () => {
    renderPage(
      <Harness
        readOnly
        initial={[{ name: 'region', label: 'Region', type: 'aixle/string@1', required: false }]}
        onChange={vi.fn()}
      />,
    );

    expect(screen.queryByRole('button', { name: 'Add input' })).not.toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Name of input 1' })).toBeDisabled();
  });

  const text = (over: Partial<RunInput> = {}): RunInput => ({
    name: 'region',
    label: 'Region',
    type: 'aixle/string@1',
    required: false,
    ...over,
  });

  it('drops the default when the type changes', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={[text({ default: 'abc' })]} onChange={onChange} />);

    await userEvent.click(screen.getByRole('combobox', { name: 'Type of input 1' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Number' }));

    expect(onChange).toHaveBeenLastCalledWith([text({ type: 'aixle/number@1' })]);
  });

  it('keeps what is typed in a number default, a decimal point included', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={[text({ type: 'aixle/number@1' })]} onChange={onChange} />);
    const field = screen.getByRole('textbox', { name: 'Default of input 1' });

    await userEvent.type(field, '1.');
    expect(field).toHaveValue('1.');
    await userEvent.type(field, '5');
    expect(onChange).toHaveBeenLastCalledWith([text({ type: 'aixle/number@1', default: 1.5 })]);

    await userEvent.clear(field);
    await userEvent.type(field, '-');
    const last = onChange.mock.calls.at(-1)?.[0] as RunInput[];
    expect(last[0]).not.toHaveProperty('default');
  });

  it('declares a yes-or-no default of no, and no default at all', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={[text({ type: 'aixle/boolean@1' })]} onChange={onChange} />);

    await userEvent.click(screen.getByRole('combobox', { name: 'Default of input 1' }));
    await userEvent.click(await screen.findByRole('option', { name: 'No' }));
    expect(onChange).toHaveBeenLastCalledWith([text({ type: 'aixle/boolean@1', default: false })]);

    await userEvent.click(screen.getByRole('combobox', { name: 'Default of input 1' }));
    await userEvent.click(await screen.findByRole('option', { name: 'No default' }));
    expect(onChange).toHaveBeenLastCalledWith([text({ type: 'aixle/boolean@1' })]);
  });

  it('stops adding at the 20 inputs the server accepts', () => {
    const rows = Array.from({ length: 20 }, (_, i) => text({ name: `n${i}`, label: `L${i}` }));
    renderPage(<Harness initial={rows} onChange={vi.fn()} />);

    expect(screen.getByRole('button', { name: 'Add input' })).toBeDisabled();
    expect(screen.getByRole('textbox', { name: 'Name of input 20' })).toBeInTheDocument();
  });

  it('shows each number row its own default after the first row is removed', async () => {
    const onChange = vi.fn();
    renderPage(
      <Harness
        initial={[
          text({ name: 'a', label: 'A', type: 'aixle/number@1', default: 1.5 }),
          text({ name: 'b', label: 'B', type: 'aixle/number@1', default: 7 }),
        ]}
        onChange={onChange}
      />,
    );

    await userEvent.click(screen.getByRole('button', { name: 'Remove input A' }));

    const field = screen.getByRole('textbox', { name: 'Default of input 1' });
    expect(field).toHaveValue('7');
    await userEvent.type(field, '1');
    expect(onChange).toHaveBeenLastCalledWith([text({ name: 'b', label: 'B', type: 'aixle/number@1', default: 71 })]);
  });
});
