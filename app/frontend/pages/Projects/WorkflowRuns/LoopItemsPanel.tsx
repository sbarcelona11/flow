import { Link } from '@inertiajs/react';
import { Anchor, Table, Text } from '@mantine/core';

import type StepRun from 'types/generated/StepRun';

import { ApprovalReviewSection, type ApprovalReview } from './ApprovalReviewSection';
import { itemLabel } from './itemLabel';

type Summary = NonNullable<StepRun['loopSummary']>;
type Item = Summary['items'][number];

const STATUS_LABELS: Record<Item['status'], string> = {
  completed: 'Done',
  failed: 'Failed',
  running: 'Running',
  waiting: 'Waiting for approval',
  not_started: 'Not started',
  cancelled: 'Cancelled',
};

function countsLine(summary: Summary): string {
  const parts = [
    [summary.completed, 'done'],
    [summary.failed, 'failed'],
    [summary.running, 'running'],
    [summary.waiting, 'waiting'],
    [summary.notStarted, 'not started'],
    [summary.cancelled, 'cancelled'],
  ] as const;
  const shown = parts.filter(([count]) => count > 0).map(([count, word]) => `${count} ${word}`);
  return shown.length > 0 ? shown.join(' · ') : 'No items';
}

interface Props {
  summary: Summary;
  /** The For each's step run and what it waits on for approval; without them there is no review section. */
  review?: { stepRunId: number; entries: ApprovalReview[]; submitPath: string };
}

/** What a For each did with its list: how many items are in each state, the approvals waiting, and one row per item. */
export function LoopItemsPanel({ summary, review }: Props) {
  const reviewing = !!review && summary.waiting > 0 && review.entries.length > 0;
  const waiting = summary.items.filter((item) => item.status === 'waiting' && item.runPath);
  return (
    <>
      <Text size="sm" role="status">
        {countsLine(summary)}
      </Text>
      {summary.waiting > 0 && (
        <div>
          <Text size="sm" fw={500}>{`${summary.waiting} of ${summary.total} approvals waiting`}</Text>
          {!reviewing && (
            <ul aria-label="Approvals waiting" style={{ margin: 0, paddingLeft: 18 }}>
              {waiting.map((item) => (
                <li key={item.index}>
                  <Anchor component={Link} size="sm" href={item.runPath as string}>
                    {`Review ${itemLabel(item, 'item')}`}
                  </Anchor>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
      {reviewing && review && (
        <ApprovalReviewSection reviews={review.entries} stepRunId={review.stepRunId} submitPath={review.submitPath} />
      )}
      {summary.items.length > 0 && (
        <Table aria-label="Items" withTableBorder fz="sm">
          <Table.Thead>
            <Table.Tr>
              <Table.Th>Item</Table.Th>
              <Table.Th>Status</Table.Th>
              <Table.Th>Run</Table.Th>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {summary.items.map((item) => (
              <Table.Tr key={item.index}>
                <Table.Td>{itemLabel(item)}</Table.Td>
                <Table.Td>{STATUS_LABELS[item.status]}</Table.Td>
                <Table.Td>
                  {item.runPath ? (
                    <Anchor
                      component={Link}
                      size="sm"
                      href={item.runPath}
                      aria-label={`Run of ${itemLabel(item, 'item')}`}
                    >
                      {`Run #${item.runId}`}
                    </Anchor>
                  ) : (
                    '—'
                  )}
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      )}
    </>
  );
}
