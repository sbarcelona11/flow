import { Button, Group, Modal, Stack, Text } from '@mantine/core';

import type { ResendableAction } from '@/types/generated';

function outcomeLabel(outcome: string | null) {
  if (outcome == null) return 'not finished';
  return outcome === 'unknown' ? 'outcome unknown' : outcome;
}

/** The confirmation before a retry that would send action calls again: lists them, then retries on confirm. */
export function ResendConfirmModal({
  actions,
  opened,
  loading,
  onClose,
  onConfirm,
}: {
  actions: ResendableAction[];
  opened: boolean;
  loading?: boolean;
  onClose: () => void;
  onConfirm: () => void;
}) {
  return (
    <Modal opened={opened} onClose={onClose} title="Send these actions again?" centered size="md">
      <Text size="sm" mb="sm">
        Retrying this run would send these actions again. Check them first.
      </Text>
      <Stack gap={4} mb="md" component="ul" pl="md">
        {actions.map((action) => (
          <li key={`${action.stepRunId}-${action.targetLabel}`}>
            <Text size="sm">
              {action.stepName ?? 'Action'} — {action.targetLabel} ({action.effect}, {outcomeLabel(action.outcome)})
            </Text>
          </li>
        ))}
      </Stack>
      <Group justify="flex-end">
        <Button variant="default" onClick={onClose}>
          Cancel
        </Button>
        <Button loading={loading} onClick={onConfirm}>
          Retry and send again
        </Button>
      </Group>
    </Modal>
  );
}
