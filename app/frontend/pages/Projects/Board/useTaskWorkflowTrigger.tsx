import { useCallback, useState, type ReactNode } from 'react';

import type { ResendableAction } from '@/types/generated';

import { ApiError, apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { triggerWorkflowApiV1ProjectTaskPath } from 'shared/routes';
import { ResendConfirmModal } from 'shared/ui/ResendConfirmModal';

import { jsonHeaders } from './types';

type Pending = { taskId: number; actions: ResendableAction[] };

function refusedActions(error: unknown): ResendableAction[] {
  if (!(error instanceof ApiError) || error.status !== 422) return [];
  const actions = (error.body as { resendableActions?: ResendableAction[] } | undefined)?.resendableActions;
  return actions ?? [];
}

/**
 * Starts the column's workflow for a task. A retry that would send action calls again is refused by the
 * server with those calls; this asks the person first and sends the confirmation they gave.
 */
export function useTaskWorkflowTrigger(
  projectId: number,
  onTriggered: () => void,
): { trigger: (taskId: number) => Promise<void>; confirmModal: ReactNode } {
  const [pending, setPending] = useState<Pending | null>(null);
  const [confirming, setConfirming] = useState(false);

  const send = useCallback(
    async (taskId: number, confirmResend: boolean) => {
      try {
        await apiRequest(triggerWorkflowApiV1ProjectTaskPath(projectId, taskId), {
          method: 'POST',
          headers: jsonHeaders,
          body: confirmResend ? JSON.stringify({ confirm_resend: true }) : undefined,
        });
        onTriggered();
      } catch (error) {
        const actions = confirmResend ? [] : refusedActions(error);
        if (actions.length > 0) setPending({ taskId, actions });
        else notifyApiFailure(error, 'The change was not saved');
      }
    },
    [projectId, onTriggered],
  );

  const trigger = useCallback((taskId: number) => send(taskId, false), [send]);

  const confirmModal = (
    <ResendConfirmModal
      opened={pending != null}
      actions={pending?.actions ?? []}
      loading={confirming}
      onClose={() => setPending(null)}
      onConfirm={async () => {
        if (!pending) return;
        setConfirming(true);
        try {
          await send(pending.taskId, true);
        } finally {
          setConfirming(false);
          setPending(null);
        }
      }}
    />
  );

  return { trigger, confirmModal };
}
