import { useEffect, useState } from 'react';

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

/**
 * The outputs of the workflow's enabled triggers, for the Start node. Fetched when `enabled` turns on, so coming back
 * to the canvas after the triggers were edited shows the current ones. `undefined` until the first answer; a failed
 * request gives no outputs.
 */
export function useStartOutputs(
  projectId: number | null,
  workflowId: number,
  enabled: boolean,
): StartOutput[] | undefined {
  const [state, setState] = useState<{ workflowId: number; outputs: StartOutput[] } | null>(null);

  useEffect(() => {
    if (!enabled || projectId == null) return;
    let current = true;
    const settle = (outputs: StartOutput[]) => {
      if (current) setState({ workflowId, outputs });
    };
    apiRequest<{ outputs: StartOutput[] }>(outputsApiV1ProjectWorkflowTriggersPath(projectId, workflowId)).then(
      (body) => settle(body.outputs ?? []),
      () => settle([]),
    );
    return () => {
      current = false;
    };
  }, [projectId, workflowId, enabled]);

  return enabled && state?.workflowId === workflowId ? state.outputs : undefined;
}
