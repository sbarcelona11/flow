import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { buildStep } from 'test/factories/step';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { draftDataStep } from './builderDraft';
import { ConditionStepFields } from './ConditionStepFields';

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
    <ConditionStepFields
      step={step}
      readOnly={readOnly}
      onFieldChange={(field, value) => {
        onChange(field, value);
        setStep((was) => ({ ...was, [field]: value }) as Step);
      }}
    />
  );
}

const start = () => buildStep({ ...draftDataStep([], 'condition'), id: -1 });

describe('Projects/Workflows/ConditionStepFields', () => {
  it('edits the condition and its inputs, and says what the verdict does', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={start()} onChange={onChange} />);

    expect(screen.getByText('Gives true or false. Steps on the other branch are skipped.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Add input' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Input name 1' }), 'total');
    await userEvent.click(screen.getByRole('textbox', { name: 'Condition' }));
    await userEvent.paste('total > `10`');

    const configs = onChange.mock.calls.filter(([field]) => field === 'kindConfig').map(([, value]) => value);
    expect(configs.at(-1)).toMatchObject({ target: 'condition', expression: 'total > `10`', arguments: { total: '' } });
    expect(screen.getByText(/Inputs you can use: total/)).toBeInTheDocument();
  });

  it('is read-only when the workflow is', () => {
    renderPage(<Harness initial={start()} readOnly onChange={vi.fn()} />);
    expect(screen.getByRole('textbox', { name: 'Condition' })).toBeDisabled();
  });
});
