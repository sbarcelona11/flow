import { Link } from '@inertiajs/react';
import { Anchor, Badge, Group, Paper, Stack, Text } from '@mantine/core';

import type StepRun from 'types/generated/StepRun';

import type { ApprovalReview } from './ApprovalReviewSection';
import { LoopItemsPanel } from './LoopItemsPanel';

const STATE_LABELS: Record<string, string> = {
  pending: 'Pending',
  running: 'Running',
  completed: 'Completed',
  failed: 'Failed',
  skipped: 'Skipped',
  cancelled: 'Cancelled',
};

/** What the link to a child run says before its workflow's name; a run that ended reads "Ran". */
const CHILD_VERBS: Record<string, string> = {
  running: 'Running',
  paused: 'Paused',
  queued: 'Waiting for a slot:',
  pending: 'Waiting to start:',
};

interface Props {
  step: StepRun;
  basePath: string;
  /** What this For each's approvals show, and where to approve them. */
  reviews?: ApprovalReview[];
  approveItemsPath?: string;
}

/** A Run a workflow node: it has no session, so it says which run it started and where to open it. */
export function RunWorkflowPanel({ step, basePath, reviews = [], approveItemsPath }: Props) {
  const name = step.stepName ?? 'Run a workflow';
  return (
    <Paper component="section" aria-label={`Run a workflow: ${name}`} withBorder p="md" radius={0}>
      <Stack gap="xs">
        <Group justify="space-between">
          <Text fw={600}>{name}</Text>
          <Badge variant="light" color={step.state === 'failed' ? 'red' : 'gray'}>
            {STATE_LABELS[step.state] ?? step.state}
          </Badge>
        </Group>
        {step.loopSummary && (
          <LoopItemsPanel
            summary={step.loopSummary}
            review={
              approveItemsPath ? { stepRunId: step.id, entries: reviews, submitPath: approveItemsPath } : undefined
            }
          />
        )}
        {!step.loopSummary &&
          step.childRuns.map((child) => (
            <Group key={child.id} gap="xs">
              <Anchor component={Link} size="sm" href={`${basePath}/workflow_runs/${child.id}`}>
                {`${CHILD_VERBS[child.state] ?? 'Ran'} ${child.workflowName ?? 'a workflow'}`}
              </Anchor>
              <Text size="sm" c="dimmed">{`Run #${child.id}`}</Text>
            </Group>
          ))}
        {step.state === 'failed' && step.errorMessage && (
          <Text size="sm" c="dimmed">
            {step.errorMessage}
          </Text>
        )}
        {step.state === 'skipped' && step.skipReason && (
          <Text size="sm" c="dimmed">
            {step.skipReason}
          </Text>
        )}
      </Stack>
    </Paper>
  );
}
