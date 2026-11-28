import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { buildStep } from 'test/factories/step';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { draftDataStep } from './builderDraft';
import { TransformStepFields } from './TransformStepFields';

function Harness({
  initial,
  readOnly = false,
  onChange,
}: {
  initial: Step;
  readOnly?: boolean;
  onChange: (f: string, v: unknown) => void;
}) {
  const [step, setStep] = useState(initial);
  return (
    <TransformStepFields
      step={step}
      readOnly={readOnly}
      onFieldChange={(field, value) => {
        onChange(field, value);
        setStep((was) => ({ ...was, [field]: value }) as Step);
      }}
    />
  );
}

const start = () => buildStep({ ...draftDataStep([], 'transform'), id: -1 });

function kindConfigs(onChange: ReturnType<typeof vi.fn>) {
  return onChange.mock.calls.filter(([field]) => field === 'kindConfig').map(([, value]) => value);
}

describe('Projects/Workflows/TransformStepFields', () => {
  it('edits inputs, expression and format', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={start()} onChange={onChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'Add input' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Input name 1' }), 'rows');
    await userEvent.click(screen.getByRole('textbox', { name: 'Input value 1' }));
    await userEvent.paste('{{output:12:rows.json}}');
    await userEvent.click(screen.getByRole('textbox', { name: 'Expression' }));
    await userEvent.paste('sum(rows[].amount)');
    await userEvent.click(screen.getByRole('radio', { name: 'Text' }));

    expect(kindConfigs(onChange).at(-1)).toEqual({
      target: 'transform',
      expression: 'sum(rows[].amount)',
      arguments: { rows: '{{output:12:rows.json}}' },
      effect: 'read',
      outputFormat: 'text',
      outputName: 'result.txt',
    });
    expect(screen.getByRole('textbox', { name: 'Output name' })).toHaveValue('result.txt');
    expect(onChange).toHaveBeenCalledWith('outputAssetSpecs', [
      { name: 'result.txt', assetType: 'file', required: true, namePattern: null },
    ]);
  });

  it('keeps a name the author typed when the format changes', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={start()} onChange={onChange} />);

    const name = screen.getByRole('textbox', { name: 'Output name' });
    await userEvent.clear(name);
    await userEvent.type(name, 'totals.json');
    await userEvent.click(screen.getByRole('radio', { name: 'Text' }));

    expect(kindConfigs(onChange).at(-1)).toMatchObject({ outputFormat: 'text', outputName: 'totals.json' });
  });

  it('shows the counter, the functions, the input hint and the effect', async () => {
    renderPage(
      <Harness
        initial={{ ...start(), kindConfig: { ...start().kindConfig, expression: 'abc', arguments: { rows: 'x' } } }}
        onChange={vi.fn()}
      />,
    );

    expect(screen.getByText('3 / 4096')).toBeInTheDocument();
    expect(screen.getByText(/pct_change/)).toBeInTheDocument();
    expect(
      screen.getByText('Use an output or a start value, for example {{context:input.region}}'),
    ).toBeInTheDocument();
    expect(screen.getByText(/Inputs you can use: rows/)).toBeInTheDocument();
    expect(screen.getByText('Read')).toBeInTheDocument();
  });

  it('is read only for a viewer', () => {
    renderPage(<Harness initial={start()} readOnly onChange={vi.fn()} />);

    expect(screen.getByRole('textbox', { name: 'Expression' })).toBeDisabled();
    expect(screen.queryByRole('button', { name: 'Add input' })).not.toBeInTheDocument();
  });
});
