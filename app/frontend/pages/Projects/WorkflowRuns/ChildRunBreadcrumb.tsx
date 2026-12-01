import { Anchor, Group, Text } from '@mantine/core';

import type WorkflowRun from 'types/generated/WorkflowRun';

interface Props {
  parent: NonNullable<WorkflowRun['parent']>;
  basePath: string;
}

/** On the page of a run another workflow's node started: who started it, and the way back to the parent run. */
export function ChildRunBreadcrumb({ parent, basePath }: Props) {
  return (
    <nav aria-label="Parent run" style={{ padding: '8px 24px' }}>
      <Group gap={6}>
        <Anchor size="sm" href={`${basePath}/workflow_runs/${parent.runId}`}>
          {`Started by ${parent.workflowName ?? 'another workflow'} (run #${parent.runId})`}
        </Anchor>
        <Text size="sm" c="dimmed">{`at ${parent.stepName}`}</Text>
      </Group>
    </nav>
  );
}
