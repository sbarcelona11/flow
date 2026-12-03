import { Alert, Button, Checkbox, Group, Modal, Stack, Text, TextInput } from '@mantine/core';
import { useEffect, useId, useState } from 'react';

import type { Step } from '@/types/generated';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { companyProjectWorkflowLoopsPath, previewCompanyProjectWorkflowLoopsPath } from 'shared/routes';

import { ForEachItemsSelect, type ListFile } from '../ForEachFields';

import type { StartOutput } from './useStartOutputs';

interface Props {
  projectId: number;
  workflowId: number;
  /** The workflow's name: the body is saved as "<name> / <loop name>". */
  workflowName: string;
  /** The draft's steps; only saved ones can be picked, the server reads the steps it has saved. */
  steps: Step[];
  /** The steps picked on the canvas. */
  initialSelected: number[];
  /** The draft differs from what is saved. */
  dirty: boolean;
  startOutputs: StartOutput[];
  onClose: () => void;
  /** The loop was made: the id of its For each step. The builder reloads the draft. */
  onMade: (stepId: number) => void;
}

type Items = NonNullable<NonNullable<Step['kindConfig']['forEach']>['items']>;

interface Plan {
  bodySteps: { key: string; name: string }[];
  bodyInputs: { name: string; type: string; boundTo: Binding | null }[];
  collects: { stepKey: string; outputName: string }[];
  warnings: string[];
}

interface Binding {
  output?: { step: number | string; file: string };
  context?: string;
}

type Verdict = { key: string; plan: Plan } | { key: string; refusal: string };

const PREVIEW_DELAY_MS = 350;
/** Stands in for the name while it is empty, so the inputs and outputs can be read before it is chosen. */
const PLACEHOLDER_NAME = 'Loop';

const isSaved = (step: Step) => step.id > 0;
const hasList = (items: Items) => Boolean(items.output || items.context);

const isPlan = (value: unknown): value is { plan: Plan } => {
  const plan = (value as { plan?: Partial<Plan> } | null | undefined)?.plan;
  return (
    typeof plan === 'object' &&
    plan !== null &&
    Array.isArray(plan.bodySteps) &&
    Array.isArray(plan.bodyInputs) &&
    Array.isArray(plan.collects)
  );
};

const isMade = (value: unknown): value is { nodeStepId: number } =>
  typeof (value as { nodeStepId?: unknown } | null | undefined)?.nodeStepId === 'number';

const refusalOf = (error: unknown, fallback: string) =>
  error instanceof ApiError || error instanceof Error ? error.message : fallback;

function itemsPayload(items: Items) {
  if (items.output) return { stepId: items.output.step, file: items.output.file };
  return { context: items.context };
}

/**
 * Turns the picked steps into a loop: what to repeat over, a name, and a preview of what the loop's workflow takes and
 * hands back before anything is created. Every sentence the server answers with is shown as the text it is.
 */
export function MakeLoopDialog({
  projectId,
  workflowId,
  workflowName,
  steps,
  initialSelected,
  dirty,
  startOutputs,
  onClose,
  onMade,
}: Props) {
  const ordered = [...steps].sort((a, b) => a.position - b.position);
  const [picked, setPicked] = useState(
    () => new Set(initialSelected.filter((id) => ordered.some((s) => s.id === id && isSaved(s)))),
  );
  const [items, setItems] = useState<Items>({});
  const [name, setName] = useState('');
  const [itemKey, setItemKey] = useState('');
  const [verdict, setVerdict] = useState<Verdict | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const problemId = useId();

  const stepIds = ordered.filter((s) => picked.has(s.id)).map((s) => s.id);
  const request = () => ({
    stepIds,
    items: itemsPayload(items),
    name: name.trim() || PLACEHOLDER_NAME,
    ...(itemKey.trim() ? { itemKey: itemKey.trim() } : {}),
  });
  const wanted = !dirty && stepIds.length > 0 && hasList(items);
  const key = JSON.stringify(wanted ? request() : null);

  const toggle = (id: number, on: boolean) =>
    setPicked((was) => {
      const next = new Set(was);
      if (on) next.add(id);
      else next.delete(id);
      return next;
    });

  useEffect(() => {
    if (!wanted) return;
    let current = true;
    const timer = setTimeout(() => {
      apiRequest<unknown>(previewCompanyProjectWorkflowLoopsPath(projectId, workflowId), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: key,
      })
        .then((answer) => {
          if (!current) return;
          setVerdict(
            isPlan(answer)
              ? { key, plan: answer.plan }
              : {
                  key,
                  refusal: 'The loop could not be checked. Reload the page, and ask for edit access if it persists.',
                },
          );
        })
        .catch((error: unknown) => {
          if (current) setVerdict({ key, refusal: refusalOf(error, 'The loop could not be checked.') });
        });
    }, PREVIEW_DELAY_MS);
    return () => {
      current = false;
      clearTimeout(timer);
    };
  }, [wanted, key, projectId, workflowId]);

  const shown = wanted && verdict?.key === key ? verdict : null;
  const plan = shown && 'plan' in shown ? shown.plan : null;
  const refusal = problem ?? (shown && 'refusal' in shown ? shown.refusal : null);
  const ready = Boolean(plan) && name.trim() !== '' && !busy && !dirty;

  const make = async () => {
    setBusy(true);
    setProblem(null);
    try {
      const made = await apiRequest<unknown>(companyProjectWorkflowLoopsPath(projectId, workflowId), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(request()),
      });
      if (!isMade(made)) {
        setProblem('The loop was not made. Reload the page, and ask for edit access if it persists.');
        return;
      }
      onMade(made.nodeStepId);
      onClose();
    } catch (error) {
      setProblem(refusalOf(error, 'The loop was not made.'));
    } finally {
      setBusy(false);
    }
  };

  const stepNamed = (id: number | string) => {
    const step = steps.find((s) => String(s.id) === String(id));
    return plainLine(step?.name ?? 'a step', 80);
  };
  const source = (binding: Binding | null) => {
    if (!binding) return 'each item of the list';
    if (binding.output) return `from ${stepNamed(binding.output.step)}: ${plainLine(binding.output.file, 60)}`;
    if (binding.context) return `from the start: ${plainLine(binding.context, 60)}`;
    return 'a fixed value';
  };
  const bodyStepName = (stepKey: string) =>
    plainLine(plan?.bodySteps.find((entry) => entry.key === stepKey)?.name ?? stepKey, 80);

  const files: ListFile[] = ordered
    .filter((step) => isSaved(step) && !picked.has(step.id))
    .flatMap((step) =>
      step.outputAssetSpecs
        .filter((spec) => !spec.namePattern && spec.name)
        .map((spec) => ({ stepName: step.name, file: spec.name, ref: step.id })),
    );

  return (
    <Modal
      opened
      onClose={() => {
        if (!busy) onClose();
      }}
      closeOnEscape={!busy}
      closeOnClickOutside={!busy}
      withCloseButton={!busy}
      title="Make loop"
      size="lg"
    >
      <Stack gap="md">
        {dirty && (
          <Alert color="yellow" title="Save the workflow first">
            A loop is made from the steps as they are saved, and this workflow has changes that are not saved yet.
          </Alert>
        )}
        <Checkbox.Group
          label="Steps in the loop"
          description="These steps become a workflow of their own, which runs once for each item."
          value={[...picked].map(String)}
          onChange={() => {}}
        >
          <Stack gap="xs" mt="xs">
            {ordered.map((step) => (
              <Checkbox
                key={step.id}
                value={String(step.id)}
                label={isSaved(step) ? plainLine(step.name, 120) : `${plainLine(step.name, 120)} (not saved yet)`}
                disabled={!isSaved(step)}
                checked={picked.has(step.id)}
                onChange={(event) => toggle(step.id, event.currentTarget.checked)}
              />
            ))}
          </Stack>
        </Checkbox.Group>
        <ForEachItemsSelect
          items={items}
          files={files}
          startOutputs={startOutputs}
          readOnly={false}
          onChange={setItems}
        />
        <TextInput label="Name" value={name} onChange={(event) => setName(event.currentTarget.value)} maxLength={120} />
        <TextInput
          label="Item key"
          description="A field that names each item, like id. Leave empty to use the position."
          value={itemKey}
          onChange={(event) => setItemKey(event.currentTarget.value)}
        />
        {refusal && (
          <Alert id={problemId} color="red" role="alert" title="The loop cannot be made">
            {plainLine(refusal, 400)}
          </Alert>
        )}
        {plan && (
          <Stack gap="xs">
            <div>
              <Text size="sm" fw={500}>
                Inputs of the loop body
              </Text>
              <ul aria-label="Inputs of the loop body">
                {plan.bodyInputs.map((input) => (
                  <li
                    key={input.name}
                  >{`${plainLine(input.name, 60)}: ${plainLine(input.type, 40)}, ${source(input.boundTo)}`}</li>
                ))}
              </ul>
            </div>
            <div>
              <Text size="sm" fw={500}>
                Outputs the loop collects
              </Text>
              {plan.collects.length === 0 ? (
                <Text size="sm" c="dimmed">
                  Nothing: no step outside the loop reads a file the loop makes.
                </Text>
              ) : (
                <ul aria-label="Outputs the loop collects">
                  {plan.collects.map((entry) => (
                    <li key={`${entry.stepKey}:${entry.outputName}`}>
                      {`${bodyStepName(entry.stepKey)}: ${plainLine(entry.outputName, 60)}, as a list`}
                    </li>
                  ))}
                </ul>
              )}
            </div>
            {plan.warnings.length > 0 && (
              <Alert color="yellow" title="Check these">
                <ul aria-label="Warnings">
                  {plan.warnings.map((warning) => (
                    <li key={warning}>{plainLine(warning, 300)}</li>
                  ))}
                </ul>
              </Alert>
            )}
          </Stack>
        )}
        <Text size="sm" c="dimmed">
          {`The body is saved now as ${plainLine(workflowName, 80)} / ${plainLine(name.trim() || '…', 80)} and stays if you discard this draft.`}
        </Text>
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose} disabled={busy}>
            Cancel
          </Button>
          <Button onClick={make} disabled={!ready} loading={busy} aria-describedby={refusal ? problemId : undefined}>
            Create loop
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}
