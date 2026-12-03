import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import { apiRequest } from 'shared/lib/apiFetch';
import { companyProjectWorkflowLoopBodyPath } from 'shared/routes';

import type { LoopBody } from './loopBody';

export type LoopBodyState =
  { status: 'loading'; body: null } | { status: 'failed'; body: null } | { status: 'ready'; body: LoopBody };

const LOADING: LoopBodyState = { status: 'loading', body: null };

const isBody = (value: unknown): value is LoopBody =>
  typeof value === 'object' &&
  value !== null &&
  typeof (value as LoopBody).available === 'boolean' &&
  Array.isArray((value as LoopBody).steps);

/** What `loop_body` answers for each loop node in `open`, read the first time it opens. A failed read can be tried again. */
export function useLoopBodies(
  projectId: number | null | undefined,
  workflowId: number | undefined,
  open: ReadonlySet<number>,
  workflowOf: (stepId: number) => number | null,
) {
  const [states, setStates] = useState<Record<string, LoopBodyState>>({});
  const [attempt, setAttempt] = useState(0);
  const requested = useRef(new Set<string>());
  const mounted = useRef(true);
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);

  const keyOf = useCallback((stepId: number) => `${stepId}:${workflowOf(stepId)}:${attempt}`, [workflowOf, attempt]);

  useEffect(() => {
    if (projectId == null || workflowId === undefined) return;
    for (const id of open) {
      const key = keyOf(id);
      if (requested.current.has(key)) continue;
      requested.current.add(key);
      const settle = (state: LoopBodyState) => {
        if (mounted.current) setStates((was) => ({ ...was, [key]: state }));
      };
      apiRequest<unknown>(companyProjectWorkflowLoopBodyPath(projectId, workflowId, { step_id: id }))
        .then((body) => settle(isBody(body) ? { status: 'ready', body } : { status: 'failed', body: null }))
        .catch(() => settle({ status: 'failed', body: null }));
    }
  }, [projectId, workflowId, open, keyOf]);

  const retry = useCallback(() => setAttempt((n) => n + 1), []);
  return useMemo(
    () => ({ stateOf: (stepId: number): LoopBodyState => states[keyOf(stepId)] ?? LOADING, retry }),
    [states, keyOf, retry],
  );
}
