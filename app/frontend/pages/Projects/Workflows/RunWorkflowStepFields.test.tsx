import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { buildRunnableWorkflow } from 'test/factories/runnableWorkflow';
import { buildStep } from 'test/factories/step';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { draftStep, newForEachStep } from './builderDraft';
import type { WorkflowIssue } from './dataFlow';
import { RunWorkflowStepFields } from './RunWorkflowStepFields';

const body = buildRunnableWorkflow();
const collectNumbers = buildStep({
  id: 5,
  name: 'Collect the numbers',
  outputAssetSpecs: [{ name: 'numbers.json', assetType: 'file', required: true }],
});

function Harness({
  initial,
  runnable = [body],
  issues = [],
  readOnly = false,
  onChange,
}: {
  initial: Step;
  runnable?: React.ComponentProps<typeof RunWorkflowStepFields>['runnable'];
  issues?: WorkflowIssue[];
  readOnly?: boolean;
  onChange: (field: string, value: unknown) => void;
}) {
  const [step, setStep] = useState(initial);
  return (
    <RunWorkflowStepFields
      step={step}
      allSteps={[collectNumbers, step]}
      runnable={runnable}
      startOutputs={[{ key: 'input.region', type: 'aixle/string@1', label: 'Region', triggers: ['manual'] }]}
      issues={issues}
      readOnly={readOnly}
      onFieldChange={(field, value) => {
        onChange(field, value);
        setStep((was) => ({ ...was, [field]: value }) as Step);
      }}
    />
  );
}

const node = (overrides: Partial<Step> = {}) =>
  buildStep({ ...draftStep([], 'Run a workflow', 'run_workflow'), id: -1, dependsOnStepIds: [5], ...overrides });

const lastConfig = (onChange: ReturnType<typeof vi.fn>) =>
  onChange.mock.calls.filter(([field]) => field === 'kindConfig').at(-1)?.[1];

describe('Projects/Workflows/RunWorkflowStepFields for each', () => {
  it('hosts the For each limits and leaves the item input to the loop', async () => {
    const onChange = vi.fn();
    const loop = buildRunnableWorkflow({
      inputs: [
        { name: 'item', label: 'Client', type: 'aixle/record@1', required: true, default: null },
        { name: 'region', label: 'Region', type: 'aixle/string@1', required: false, default: null },
      ],
    });
    renderPage(
      <Harness
        initial={{ ...node(), kindConfig: { ...newForEachStep([]).kindConfig, workflowId: 7 } }}
        runnable={[loop]}
        onChange={onChange}
      />,
    );

    expect(screen.getByRole('textbox', { name: 'Max items' })).toHaveValue('25');
    expect(screen.getByRole('textbox', { name: 'Region value' })).toBeInTheDocument();
    expect(screen.queryByRole('textbox', { name: 'Client value' })).not.toBeInTheDocument();
    expect(screen.queryByText(/Estimated cost/)).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('combobox', { name: 'Items' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Collect the numbers: numbers.json' }));
    expect(lastConfig(onChange).forEach.items).toEqual({ output: { step: 5, file: 'numbers.json' } });
    expect(onChange.mock.calls.filter(([field]) => field === 'outputAssetSpecs').at(-1)?.[1]).toEqual([
      { name: 'run/items.json', assetType: 'file', required: true, namePattern: null },
    ]);
  });

  it('keeps the For each settings when another workflow is picked', async () => {
    const onChange = vi.fn();
    renderPage(
      <Harness initial={{ ...node(), kindConfig: { ...newForEachStep([]).kindConfig } }} onChange={onChange} />,
    );

    await userEvent.click(screen.getByRole('combobox', { name: 'Workflow to run' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Client report' }));
    expect(lastConfig(onChange)).toMatchObject({ workflowId: 7, forEach: { maxItems: 25 } });
  });
});

describe('Projects/Workflows/RunWorkflowStepFields', () => {
  it('maps the body inputs and picks outputs', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={node()} onChange={onChange} />);

    await userEvent.click(screen.getByRole('combobox', { name: 'Workflow to run' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Client report' }));
    expect(lastConfig(onChange)).toMatchObject({ workflowId: 7, inputs: {}, collect: [] });

    await userEvent.type(screen.getByRole('textbox', { name: 'Client value' }), 'Acme');
    expect(lastConfig(onChange).inputs).toEqual({ client_name: { literal: 'Acme' } });

    await userEvent.clear(screen.getByRole('textbox', { name: 'Client value' }));
    await userEvent.click(screen.getByRole('combobox', { name: /^Client/ }));
    await userEvent.click(await screen.findByRole('option', { name: 'Collect the numbers: numbers.json' }));
    expect(lastConfig(onChange).inputs).toEqual({ client_name: { output: { step: 5, file: 'numbers.json' } } });
    expect(screen.getByRole('textbox', { name: 'Client value' })).toBeDisabled();

    await userEvent.click(screen.getByRole('combobox', { name: /^Client/ }));
    await userEvent.click(await screen.findByRole('option', { name: 'Start: Region' }));
    expect(lastConfig(onChange).inputs).toEqual({ client_name: { context: 'input.region' } });

    await userEvent.click(screen.getByRole('checkbox', { name: 'Write the report: report.md' }));
    expect(lastConfig(onChange).collect).toEqual([{ stepKey: '12', outputName: 'report.md' }]);
    expect(onChange).toHaveBeenCalledWith('outputAssetSpecs', [
      { name: 'run/report.md', assetType: 'file', required: true, namePattern: null },
    ]);

    await userEvent.click(screen.getByRole('checkbox', { name: 'Write the report: report.md' }));
    expect(lastConfig(onChange).collect).toEqual([]);
  });

  it('starts over when another workflow is picked', async () => {
    const onChange = vi.fn();
    const other = buildRunnableWorkflow({ id: 8, name: 'Invoice run', inputs: [], outputs: [] });
    renderPage(
      <Harness
        initial={node({
          kindConfig: {
            workflowId: 7,
            inputs: { client_name: { literal: 'Acme' } },
            collect: [{ stepKey: '12', outputName: 'report.md' }],
            budgetCents: 500,
          },
        })}
        runnable={[body, other]}
        onChange={onChange}
      />,
    );

    await userEvent.click(screen.getByRole('combobox', { name: 'Workflow to run' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Invoice run' }));

    expect(lastConfig(onChange)).toEqual({ workflowId: 8, inputs: {}, collect: [], budgetCents: 500 });
  });

  it('keeps every output that is checked', async () => {
    const onChange = vi.fn();
    const two = buildRunnableWorkflow({
      outputs: [
        { stepKey: '12', stepName: 'Write', outputName: 'a.md', type: 'aixle/string@1' },
        { stepKey: '12', stepName: 'Write', outputName: 'b.md', type: 'aixle/string@1' },
      ],
    });
    renderPage(
      <Harness
        initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect: [] } })}
        runnable={[two]}
        onChange={onChange}
      />,
    );

    await userEvent.click(screen.getByRole('checkbox', { name: 'Write: a.md' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Write: b.md' }));

    expect(lastConfig(onChange).collect).toEqual([
      { stepKey: '12', outputName: 'a.md' },
      { stepKey: '12', outputName: 'b.md' },
    ]);
  });

  it('names an input source that is gone instead of hiding it', () => {
    renderPage(
      <Harness
        initial={node({
          kindConfig: { workflowId: 7, inputs: { client_name: { output: { step: 99, file: 'old.md' } } }, collect: [] },
        })}
        onChange={vi.fn()}
      />,
    );

    expect(screen.getByRole('combobox', { name: /^Client/ })).toHaveValue('old.md (not available)');
  });

  it('shows the body effect and estimate', () => {
    const send = buildRunnableWorkflow({ effect: 'send', estimate: { cents: 150, agents: false } });
    const { unmount } = renderPage(
      <Harness
        initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect: [] } })}
        runnable={[send]}
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByText('Effect: send (from Client report)')).toBeInTheDocument();
    expect(screen.getByText('Estimated cost: about $1.50 per run')).toBeInTheDocument();
    unmount();

    const agents = buildRunnableWorkflow({ estimate: { cents: 0, agents: true } });
    renderPage(
      <Harness
        initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect: [] } })}
        runnable={[agents]}
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByText('Estimated cost: agent steps not estimated')).toBeInTheDocument();
  });

  it('sets and clears the budget cap on the node', async () => {
    const onChange = vi.fn();
    renderPage(
      <Harness initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect: [] } })} onChange={onChange} />,
    );

    await userEvent.type(screen.getByRole('textbox', { name: 'Budget cap (USD)' }), '2.5');
    expect(lastConfig(onChange)).toMatchObject({ workflowId: 7, budgetCents: 250 });

    await userEvent.clear(screen.getByRole('textbox', { name: 'Budget cap (USD)' }));
    expect(lastConfig(onChange)).not.toHaveProperty('budgetCents');
  });

  it('keeps a body that is no longer offered visible', () => {
    const issue: WorkflowIssue = {
      severity: 'error',
      code: 'output_undeclared',
      stepKey: 'new-1',
      field: 'inputs.client_name',
      message: 'Run a workflow reads numbers.json, which Collect does not declare as an output.',
    };
    renderPage(
      <Harness
        initial={node({
          kindConfig: { workflowId: 99, inputs: {}, collect: [{ stepKey: '3', outputName: 'gone.md' }] },
        })}
        runnable={[body]}
        issues={[issue]}
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByRole('combobox', { name: 'Workflow to run' })).toHaveValue('Workflow 99 (not available)');
    expect(screen.queryByRole('textbox', { name: 'Client value' })).not.toBeInTheDocument();
  });

  it("shows the server's message about an input and an output the body no longer has", () => {
    const issue: WorkflowIssue = {
      severity: 'error',
      code: 'output_undeclared',
      stepKey: 'new-1',
      field: 'inputs.client_name',
      message: 'Run a workflow reads numbers.json, which Collect does not declare as an output.',
    };
    renderPage(
      <Harness
        initial={node({
          kindConfig: { workflowId: 7, inputs: {}, collect: [{ stepKey: '3', outputName: 'gone.md' }] },
        })}
        issues={[issue]}
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByRole('list', { name: 'Problems with Client' })).toHaveTextContent(
      'which Collect does not declare',
    );
    expect(screen.getByRole('checkbox', { name: 'Step 3: gone.md (not available)' })).toBeChecked();
  });

  it('is read-only when the workflow is', () => {
    renderPage(
      <Harness
        initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect: [] } })}
        readOnly
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByRole('combobox', { name: 'Workflow to run' })).toBeDisabled();
    expect(screen.getByRole('textbox', { name: 'Client value' })).toBeDisabled();
    expect(screen.getByRole('checkbox', { name: 'Write the report: report.md' })).toBeDisabled();
  });

  it('stops offering outputs past the twenty a node can take', () => {
    const outputs = Array.from({ length: 21 }, (_, i) => ({
      stepKey: '12',
      stepName: 'Write',
      outputName: `file-${i}.md`,
      type: 'aixle/string@1',
    }));
    const collect = outputs.slice(0, 20).map(({ stepKey, outputName }) => ({ stepKey, outputName }));
    renderPage(
      <Harness
        initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect } })}
        runnable={[buildRunnableWorkflow({ outputs })]}
        onChange={vi.fn()}
      />,
    );
    expect(screen.getByRole('checkbox', { name: 'Write: file-20.md' })).toBeDisabled();
    expect(screen.getByRole('checkbox', { name: 'Write: file-0.md' })).toBeEnabled();
  });

  it('labels the outputs group with a legend that holds text only, not a paragraph', () => {
    renderPage(
      <Harness initial={node({ kindConfig: { workflowId: 7, inputs: {}, collect: [] } })} onChange={vi.fn()} />,
    );

    expect(screen.getByRole('group', { name: 'Outputs to use' })).toBeInTheDocument();
    expect(screen.getByText('Outputs to use').tagName).toBe('SPAN');
  });
});
