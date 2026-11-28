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
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'since');
    await userEvent.type(screen.getByRole('textbox', { name: 'Label' }), 'Since');
    await userEvent.click(screen.getByRole('combobox', { name: 'Type' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Date' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Required' }));

    expect(onChange).toHaveBeenLastCalledWith([
      { name: 'since', label: 'Since', type: 'aixle/date@1', required: true },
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

    await userEvent.type(screen.getByRole('textbox', { name: 'Default' }), 'EU');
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
    expect(screen.getByRole('textbox', { name: 'Name' })).toBeDisabled();
  });
});
