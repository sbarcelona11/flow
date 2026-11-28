import { useCallback, useEffect, useState } from 'react';

import { apiRequest } from 'shared/lib/apiFetch';
import { outputsApiV1ProjectWorkflowTriggersPath } from 'shared/routes';

/** One value the workflow's triggers put into a run's context, which a block input can be bound to. */
export interface StartOutput {
  key: string;
  type: string | null;
  label: string;
  /** The kinds of trigger that provide it. */
  triggers: string[];
}

export interface StartOutputs {
  /** `undefined` until the first answer; `[]` is a loaded workflow with no enabled trigger. */
  outputs: StartOutput[] | undefined;
  /** The first load failed. A failed refetch keeps the last good outputs and is not reported. */
  failed: boolean;
  retry: () => void;
}

interface State {
  workflowId: number;
  outputs: StartOutput[] | undefined;
  failed: boolean;
}

/**
 * The outputs of the workflow's enabled triggers, for the Start node. Read when `enabled` turns on, so coming back to
 * the canvas after the triggers were edited shows the current ones; the last answer is kept while disabled.
 */
export function useStartOutputs(projectId: number | null, workflowId: number, enabled: boolean): StartOutputs {
  const [state, setState] = useState<State | null>(null);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    if (!enabled || projectId == null) return;
    let current = true;
    const settle = (next: (was: State | null) => State) => {
      if (current) setState(next);
    };
    apiRequest<{ outputs: StartOutput[] }>(outputsApiV1ProjectWorkflowTriggersPath(projectId, workflowId)).then(
      (body) => settle(() => ({ workflowId, outputs: body.outputs ?? [], failed: false })),
      () =>
        settle((was) =>
          was?.workflowId === workflowId && was.outputs !== undefined
            ? was
            : { workflowId, outputs: undefined, failed: true },
        ),
    );
    return () => {
      current = false;
    };
  }, [projectId, workflowId, enabled, attempt]);

  const retry = useCallback(() => setAttempt((n) => n + 1), []);
  const mine = state?.workflowId === workflowId ? state : null;
  return { outputs: mine?.outputs, failed: mine?.failed ?? false, retry };
}
