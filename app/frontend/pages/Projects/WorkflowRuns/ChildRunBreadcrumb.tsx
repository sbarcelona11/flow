import { Anchor, Group, Text } from '@mantine/core';

import type WorkflowRun from 'types/generated/WorkflowRun';

interface Props {
  parent: NonNullable<WorkflowRun['parent']>;
  basePath: string;
}

/** "Item 3 of 25 (Acme)": the position, the size of the list and, when the node names its items, the key. */
function itemPhrase({ itemIndex, itemKey, itemsTotal }: Props['parent']): string {
  const position = `Item ${(itemIndex ?? 0) + 1}${itemsTotal == null ? '' : ` of ${itemsTotal}`}`;
  return itemKey && itemKey !== String(itemIndex) ? `${position} (${itemKey})` : position;
}

/** On the page of a run another workflow's node started: who started it, and the way back to the parent run. */
export function ChildRunBreadcrumb({ parent, basePath }: Props) {
  const label =
    parent.itemIndex == null
      ? `Started by ${parent.workflowName ?? 'another workflow'} (run #${parent.runId})`
      : `${itemPhrase(parent)} of ${parent.workflowName ?? 'another workflow'} run #${parent.runId}`;
  return (
    <nav aria-label="Parent run" style={{ padding: '8px 24px' }}>
      <Group gap={6}>
        <Anchor size="sm" href={`${basePath}/workflow_runs/${parent.runId}`}>
          {label}
        </Anchor>
        <Text size="sm" c="dimmed">{`at ${parent.stepName}`}</Text>
      </Group>
    </nav>
  );
}
