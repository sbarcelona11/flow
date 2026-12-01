import { Checkbox, Select, Text, TextInput } from '@mantine/core';

import type { RunnableWorkflow, Step } from '@/types/generated';

import { formatCapCents } from 'shared/lib/budgetCap';
import { plainLine } from 'shared/resources/connectors/reviewText';

import { BudgetCapField } from './BudgetCapField';
import { RUN_WORKFLOW_COLLECT_MAX, runWorkflowOutputSpecs } from './builderDraft';
import classes from './BuilderPage.module.css';
import type { StartOutput } from './canvas/useStartOutputs';
import type { WorkflowIssue } from './dataFlow';
import { upstreamIds } from './dataFlow';
import { INPUT_STYLES } from './inputStyles';
import { IssueList } from './IssueList';
import { producerRef } from './portBindings';

type Config = Step['kindConfig'];
type Binding = NonNullable<Config['inputs']>[string];
type SourceStep = Pick<Step, 'id' | 'name' | 'kind' | 'dependsOnStepIds' | 'outputAssetSpecs'>;

/** The server caps a typed value at 4 KB of bytes, not characters. */
const LITERAL_MAX_BYTES = 4096;
const encoder = new TextEncoder();

function clipToBytes(value: string): string {
  if (encoder.encode(value).length <= LITERAL_MAX_BYTES) return value;
  let clipped = '';
  let used = 0;
  for (const char of value) {
    used += encoder.encode(char).length;
    if (used > LITERAL_MAX_BYTES) break;
    clipped += char;
  }
  return clipped;
}

const outputValue = (step: number | string, file: string) => `out:${step}:${file}`;
const contextValue = (key: string) => `ctx:${key}`;

const typeName = (type: string) => type.replace(/^aixle\//, '').replace(/@\d+$/, '');

const without = (config: Config, key: keyof Config): Config =>
  Object.fromEntries(Object.entries(config).filter(([name]) => name !== key));

function selected(binding: Binding | undefined): string | null {
  if (binding?.output) return outputValue(binding.output.step, binding.output.file);
  if (binding?.context) return contextValue(binding.context);
  return null;
}

interface Props {
  step: Pick<Step, 'id' | 'name' | 'kindConfig' | 'dependsOnStepIds'>;
  /** Every step of the workflow: the files of the ones this node runs after are offered as sources. */
  allSteps: SourceStep[];
  runnable: RunnableWorkflow[];
  startOutputs: StartOutput[];
  issues: WorkflowIssue[];
  readOnly: boolean;
  onFieldChange: (field: string, value: unknown) => void;
}

export function RunWorkflowStepFields({
  step,
  allSteps,
  runnable,
  startOutputs,
  issues,
  readOnly,
  onFieldChange,
}: Props) {
  const config = step.kindConfig;
  const body = runnable.find((workflow) => workflow.id === config.workflowId);
  const inputs = config.inputs ?? {};
  const collect = config.collect ?? [];

  const update = (next: Config) => {
    onFieldChange('kindConfig', next);
    onFieldChange('outputAssetSpecs', runWorkflowOutputSpecs(next));
  };

  const pickBody = (value: string | null) => {
    update({
      ...without(config, 'workflowId'),
      ...(value ? { workflowId: Number(value) } : {}),
      inputs: {},
      collect: [],
    });
  };

  const setBinding = (name: string, binding: Binding | null) => {
    const rest = Object.fromEntries(Object.entries(inputs).filter(([key]) => key !== name));
    update({ ...config, inputs: binding ? { ...rest, [name]: binding } : rest });
  };

  const upstream = upstreamIds(allSteps, step.id);
  const files = allSteps
    .filter((source) => upstream.has(source.id))
    .flatMap((source) =>
      source.outputAssetSpecs
        .filter((spec) => !spec.namePattern && spec.name)
        .map((spec) => ({
          stepName: source.name,
          file: spec.name,
          ref: producerRef(source.id),
          value: outputValue(producerRef(source.id), spec.name),
        })),
    );

  const sourceData = (current: string | null, file: string | undefined) => [
    ...(files.length > 0
      ? [
          {
            group: 'Earlier steps',
            items: files.map((option) => ({
              value: option.value,
              label: `${plainLine(option.stepName, 80)}: ${plainLine(option.file, 60)}`,
            })),
          },
        ]
      : []),
    ...(startOutputs.length > 0
      ? [
          {
            group: 'Start',
            items: startOutputs.map((output) => ({
              value: contextValue(output.key),
              label: `Start: ${plainLine(output.label, 80)}`,
            })),
          },
        ]
      : []),
    ...(current &&
    !files.some((option) => option.value === current) &&
    !startOutputs.some((o) => contextValue(o.key) === current)
      ? [
          {
            group: 'Not available',
            items: [{ value: current, label: `${plainLine(file ?? current, 80)} (not available)` }],
          },
        ]
      : []),
  ];

  const toggleOutput = (stepKey: string, outputName: string, on: boolean) => {
    const rest = collect.filter((entry) => !(entry.stepKey === stepKey && entry.outputName === outputName));
    update({ ...config, collect: on ? [...rest, { stepKey, outputName }] : rest });
  };

  const listed = [
    ...(body?.outputs ?? []).map((output) => ({ ...output, missing: false })),
    ...collect
      .filter((entry) => !body?.outputs.some((o) => o.stepKey === entry.stepKey && o.outputName === entry.outputName))
      .map((entry) => ({ ...entry, stepName: `Step ${entry.stepKey}`, type: '', missing: true })),
  ];

  const setBudget = (cents: number | null) => {
    const rest = without(config, 'budgetCents');
    update(cents == null ? rest : { ...rest, budgetCents: cents });
  };

  const workflowOptions = [
    ...runnable.map((workflow) => ({ value: String(workflow.id), label: workflow.name })),
    ...(config.workflowId != null && !body
      ? [{ value: String(config.workflowId), label: `Workflow ${config.workflowId} (not available)` }]
      : []),
  ];

  const estimate = body
    ? body.estimate.agents
      ? body.estimate.cents > 0
        ? `Estimated cost: about ${formatCapCents(body.estimate.cents)} per run, agent steps not estimated`
        : 'Estimated cost: agent steps not estimated'
      : `Estimated cost: about ${formatCapCents(body.estimate.cents)} per run`
    : null;

  const inputIssues = issues.filter((issue) => issue.field.startsWith('inputs.'));

  return (
    <>
      <div style={{ marginBottom: 12 }}>
        <Select
          label="Workflow to run"
          placeholder="Pick a workflow"
          data={workflowOptions}
          value={config.workflowId == null ? null : String(config.workflowId)}
          disabled={readOnly}
          searchable
          clearable
          nothingFoundMessage="This project has no other workflow to run"
          comboboxProps={{ withinPortal: true }}
          styles={INPUT_STYLES}
          onChange={pickBody}
        />
        <div className={classes.consequence}>
          The workflow runs as its own run when this step starts, and this step waits for it to finish.
        </div>
        {body && (
          <>
            <div className={classes.consequence}>{`Effect: ${body.effect} (from ${body.name})`}</div>
            <div className={classes.consequence}>{estimate}</div>
          </>
        )}
      </div>

      {body && body.inputs.length > 0 && (
        <div style={{ marginBottom: 12 }}>
          <Text size="sm" fw={500} mb={4}>
            Inputs
          </Text>
          {body.inputs.map((input) => {
            const binding = inputs[input.name];
            const current = selected(binding);
            return (
              <div key={input.name} style={{ marginBottom: 10 }}>
                <Select
                  label={input.label}
                  description={`${input.required && input.default == null ? 'Required' : 'Optional'}, ${typeName(input.type)}`}
                  placeholder="Not connected"
                  data={sourceData(current, binding?.output?.file)}
                  value={current}
                  disabled={readOnly}
                  clearable
                  comboboxProps={{ withinPortal: true }}
                  nothingFoundMessage="No earlier step has an output to read"
                  styles={INPUT_STYLES}
                  onChange={(value) => {
                    if (value === null) return setBinding(input.name, null);
                    const start = startOutputs.find((output) => contextValue(output.key) === value);
                    if (start) return setBinding(input.name, { context: start.key });
                    const option = files.find((file) => file.value === value);
                    if (option) setBinding(input.name, { output: { step: option.ref, file: option.file } });
                  }}
                />
                <TextInput
                  aria-label={`${input.label} value`}
                  placeholder="Or type a value"
                  size="xs"
                  mt={4}
                  disabled={readOnly || current != null}
                  value={binding?.literal ?? ''}
                  styles={INPUT_STYLES}
                  onChange={(event) => {
                    const literal = clipToBytes(event.currentTarget.value);
                    setBinding(input.name, literal === '' ? null : { literal });
                  }}
                />
                <IssueList
                  issues={inputIssues.filter((issue) => issue.field === `inputs.${input.name}`)}
                  fixLabel={() => null}
                  onFix={() => undefined}
                  label={`Problems with ${input.label}`}
                />
              </div>
            );
          })}
        </div>
      )}

      {body && (
        <fieldset style={{ border: 0, padding: 0, margin: '0 0 12px' }}>
          <legend style={{ padding: 0 }}>
            <Text size="sm" fw={500} mb={4}>
              Outputs to use
            </Text>
          </legend>
          {listed.length === 0 ? (
            <div className={classes.consequence}>{`${body.name} declares no files to take.`}</div>
          ) : (
            listed.map((output) => {
              const checked = collect.some(
                (entry) => entry.stepKey === output.stepKey && entry.outputName === output.outputName,
              );
              return (
                <Checkbox
                  key={`${output.stepKey}/${output.outputName}`}
                  mb={4}
                  label={`${output.stepName}: ${output.outputName}${output.missing ? ' (not available)' : ''}`}
                  checked={checked}
                  disabled={readOnly || (!checked && collect.length >= RUN_WORKFLOW_COLLECT_MAX)}
                  onChange={(event) => toggleOutput(output.stepKey, output.outputName, event.currentTarget.checked)}
                />
              );
            })
          )}
          <div className={classes.consequence}>
            The files you pick are copied into this run, under {config.outputName || 'run'}/, for later steps to read.
          </div>
        </fieldset>
      )}

      <BudgetCapField
        id={`run-workflow-budget-${step.id}`}
        label="Budget cap (USD)"
        help="Covers the run this step starts and everything it starts. Leave empty to use the workflow's own cap, if any."
        cents={config.budgetCents ?? null}
        readOnly={readOnly}
        onChange={setBudget}
      />
    </>
  );
}
