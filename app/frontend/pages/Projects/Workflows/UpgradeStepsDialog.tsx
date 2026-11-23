import { Alert, Button, Checkbox, Group, Loader, Modal, Stack, Text } from '@mantine/core';
import { useEffect, useMemo, useState } from 'react';

import type { ModuleBlock, Step, Workflow } from '@/types/generated';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { apiV1ProjectWorkflowStepUpgradesPath, diffApiV1ProjectBlocksPath } from 'shared/routes';

import type { WorkflowIssue } from './dataFlow';
import { newerVersion } from './useBlocks';

/** What `step_upgrades` answers for a move that saved: the workflow as the builder holds it after a Save. */
export interface StepUpgradeResult {
  workflow: Workflow;
  steps: Step[];
  currentVersionNumber: number;
  issues?: WorkflowIssue[];
}

interface PortChange {
  kind: string;
  name: string | null;
  from: string | null;
  to: string | null;
  breaking: boolean;
}

interface PortDiff {
  changes: PortChange[];
  breaking: boolean;
}

const WORDS: Record<string, (change: PortChange) => string> = {
  in_added: (c) => `Input ${c.name} is added (${c.to}).`,
  in_removed: (c) => `Input ${c.name} is removed.`,
  in_retyped: (c) => `Input ${c.name} changes type from ${c.from} to ${c.to}.`,
  out_added: (c) => `Output ${c.name} is added (${c.to}).`,
  out_removed: (c) => `Output ${c.name} is removed.`,
  out_retyped: (c) => `Output ${c.name} changes type from ${c.from} to ${c.to}.`,
  setting_added: (c) => `Setting ${c.name} is added.`,
  setting_removed: (c) => `Setting ${c.name} is removed.`,
  setting_now_required: (c) => `Setting ${c.name} is now required.`,
  effect_raised: (c) => `The effect is raised from ${c.from ?? 'none'} to ${c.to}.`,
  uses_changed: (c) => `It now calls ${c.to ?? 'another operation'} instead of ${c.from ?? 'its old operation'}.`,
  executor_changed: (c) => `It now runs as ${c.to} instead of ${c.from}.`,
};

const describeChange = (change: PortChange) => WORDS[change.kind]?.(change) ?? `${change.kind} ${change.name ?? ''}`;

const NO_DIFF_TEXT = 'Nothing changes in its inputs, outputs or settings.';

interface Candidate {
  step: Step;
  from: string;
  to: string;
}

interface Props {
  projectId: number;
  workflowId: number;
  baseVersion: number;
  steps: Step[];
  blocks: ModuleBlock[];
  /** The step the dialog was opened from; it starts chosen. Without one, every step starts chosen. */
  initialStepId?: number;
  onMoved: (result: StepUpgradeResult) => void;
  onClose: () => void;
}

const refusalsOf = (error: unknown): string[] => {
  if (error instanceof ApiError) {
    const refusals = (error.body as { refusals?: unknown } | null)?.refusals;
    if (Array.isArray(refusals) && refusals.length > 0) return refusals.map(String);
    return [error.message];
  }
  return ['The steps were not moved.'];
};

/** Moves chosen action steps to the newest installed version of their block, showing what changes first. */
export function UpgradeStepsDialog({
  projectId,
  workflowId,
  baseVersion,
  steps,
  blocks,
  initialStepId,
  onMoved,
  onClose,
}: Props) {
  const { candidates, grouped } = useMemo(() => {
    const found: Candidate[] = [];
    const skipped: Step[] = [];
    for (const step of steps) {
      const from = step.kind === 'action' ? step.kindConfig.block : null;
      const newer = from ? newerVersion(blocks, from) : null;
      if (!from || !newer) continue;
      if (step.composite) skipped.push(step);
      else found.push({ step, from, to: newer.key });
    }
    return { candidates: found, grouped: skipped };
  }, [steps, blocks]);

  const [chosen, setChosen] = useState<number[]>(() =>
    candidates.filter((c) => initialStepId == null || c.step.id === initialStepId).map((c) => c.step.id),
  );
  const [diffs, setDiffs] = useState<Record<string, PortDiff | 'error'>>({});
  const [busy, setBusy] = useState(false);
  const [refusals, setRefusals] = useState<string[]>([]);

  const pairs = useMemo(() => [...new Set(candidates.map((c) => `${c.from} ${c.to}`))], [candidates]);

  useEffect(() => {
    let live = true;
    for (const pair of pairs) {
      const [from, to] = pair.split(' ');
      apiRequest<PortDiff>(diffApiV1ProjectBlocksPath(projectId, { from, to }))
        .then((diff) => live && setDiffs((was) => ({ ...was, [pair]: diff })))
        .catch(() => live && setDiffs((was) => ({ ...was, [pair]: 'error' })));
    }
    return () => {
      live = false;
    };
  }, [pairs, projectId]);

  const toggle = (id: number, on: boolean) => setChosen((was) => (on ? [...was, id] : was.filter((x) => x !== id)));

  const move = async () => {
    setBusy(true);
    setRefusals([]);
    let version = baseVersion;
    let last: StepUpgradeResult | null = null;
    try {
      const targets = [...new Set(candidates.filter((c) => chosen.includes(c.step.id)).map((c) => c.to))];
      for (const to of targets) {
        const stepIds = candidates.filter((c) => c.to === to && chosen.includes(c.step.id)).map((c) => c.step.id);
        last = await apiRequest<StepUpgradeResult>(apiV1ProjectWorkflowStepUpgradesPath(projectId, workflowId), {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ stepIds, toRef: to, baseVersion: version }),
        });
        version = last.currentVersionNumber;
      }
      if (last) onMoved(last);
      onClose();
    } catch (error) {
      setRefusals(refusalsOf(error));
      // A move that saved before a later one was refused still changed the workflow.
      if (last) onMoved(last);
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal opened onClose={onClose} title="Upgrade steps to a newer block version" size="lg">
      <Stack gap="md">
        {candidates.length === 0 && <Text size="sm">No step in this workflow uses an older version of a block.</Text>}
        {candidates.map(({ step, from, to }) => {
          const diff = diffs[`${from} ${to}`];
          return (
            <Stack key={step.id} gap={4}>
              <Checkbox
                checked={chosen.includes(step.id)}
                onChange={(event) => toggle(step.id, event.currentTarget.checked)}
                label={`${plainLine(step.name, 80)}: ${from} to ${to}`}
              />
              <Stack gap={2} pl={28}>
                {diff === undefined && <Loader size="xs" aria-label="Loading what changes" />}
                {diff === 'error' && <Text size="xs">What changes could not be loaded.</Text>}
                {diff && diff !== 'error' && diff.changes.length === 0 && <Text size="xs">{NO_DIFF_TEXT}</Text>}
                {diff &&
                  diff !== 'error' &&
                  diff.changes.map((change) => (
                    <Text key={`${change.kind}:${change.name}`} size="xs" c={change.breaking ? 'red' : undefined}>
                      {describeChange(change)}
                      {change.breaking ? ' This may break the step.' : ''}
                    </Text>
                  ))}
              </Stack>
            </Stack>
          );
        })}
        {grouped.length > 0 && (
          <Text size="xs">
            {`${grouped.map((s) => plainLine(s.name, 80)).join(', ')}: steps that belong to a block group can't be moved yet.`}
          </Text>
        )}
        {refusals.length > 0 && (
          <Alert color="red" role="alert" title="The steps were not moved">
            {refusals.map((line) => (
              <Text key={line} size="sm">
                {line}
              </Text>
            ))}
          </Alert>
        )}
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose}>
            Cancel
          </Button>
          <Button
            loading={busy}
            disabled={chosen.length === 0}
            onClick={move}
          >{`Move ${chosen.length} ${chosen.length === 1 ? 'step' : 'steps'} to the new version`}</Button>
        </Group>
      </Stack>
    </Modal>
  );
}
