import { Alert, Button, Menu, Text } from '@mantine/core';
import { IconAlertTriangle } from '@tabler/icons-react';

import type { RecentRun } from '@/types/generated';

import { formatDateTimeShort } from 'shared/lib/formatDate';

export type RunChoice = number | 'none';

interface Props {
  recentRuns: RecentRun[];
  shownRunId: number | null;
  notFound: boolean;
  onPick: (choice: RunChoice) => void;
}

/** Chooses which run's states the builder canvas shows. */
export function RunPicker({ recentRuns, shownRunId, notFound, onPick }: Props) {
  const latest = recentRuns.find((run) => !run.draftTest);
  const latestTest = recentRuns.find((run) => run.draftTest);
  const label = notFound ? 'Run not found' : shownRunId != null ? `Showing run #${shownRunId}` : 'No run shown';

  return (
    <Menu position="bottom-end" withinPortal>
      <Menu.Target>
        <Button size="compact-xs" variant="default">
          {label} ▾
        </Button>
      </Menu.Target>
      <Menu.Dropdown>
        {latest && <Menu.Item onClick={() => onPick(latest.id)}>Latest run</Menu.Item>}
        {latestTest && <Menu.Item onClick={() => onPick(latestTest.id)}>Latest test run</Menu.Item>}
        {recentRuns.length > 0 && <Menu.Label>Recent runs</Menu.Label>}
        {recentRuns.map((run) => (
          <Menu.Item key={run.id} onClick={() => onPick(run.id)}>
            #{run.id} · {run.state.replaceAll('_', ' ')} · {formatDateTimeShort(run.createdAt)}
          </Menu.Item>
        ))}
        {recentRuns.length > 0 && <Menu.Divider />}
        <Menu.Item onClick={() => onPick('none')}>Don&apos;t show a run</Menu.Item>
      </Menu.Dropdown>
    </Menu>
  );
}

/** Says the shown run ran another version of the workflow, and names its steps the canvas no longer has. */
export function StaleRunBanner({ gone }: { gone: string[] }) {
  return (
    <Alert role="status" color="yellow" variant="light" p="xs" icon={<IconAlertTriangle size={16} aria-hidden />}>
      <Text size="xs">
        This run used an earlier version of the workflow. States are shown on the steps that still exist.
      </Text>
      {gone.length > 0 && <Text size="xs">Not on the canvas any more: {gone.join(', ')}</Text>}
    </Alert>
  );
}
