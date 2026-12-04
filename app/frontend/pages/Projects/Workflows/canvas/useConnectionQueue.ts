import type { Connection } from '@xyflow/react';
import { useCallback, useEffect, useRef, useState } from 'react';

import type { Step } from '@/types/generated';

import { membersOf } from '../composites';

/** What an insertion made: one step, or the group a composite block expanded into. */
export type Made = { kind: 'step'; stepId: number } | { kind: 'group'; instance: string };

interface Queued {
  made: Made;
  connect: (made: Made) => Connection | Connection[];
}

const isInDraft = (steps: Step[], made: Made) =>
  made.kind === 'step' ? steps.some((s) => s.id === made.stepId) : membersOf(steps, made.instance).length > 0;

/**
 * Connections that wait for the node their insertion makes: each is applied once, as soon as its node is in `steps`.
 * `apply` must be the canvas's own connect path, so the types are checked and a refusal is shown as for a drag.
 */
export function useConnectionQueue(steps: Step[], apply: (connection: Connection) => void) {
  const queue = useRef<Queued[]>([]);
  const [queued, setQueued] = useState(0);
  const applyRef = useRef(apply);
  useEffect(() => {
    applyRef.current = apply;
  });

  useEffect(() => {
    const ready = queue.current.filter((item) => isInDraft(steps, item.made));
    if (ready.length === 0) return;
    queue.current = queue.current.filter((item) => !ready.includes(item));
    for (const { made, connect } of ready) [connect(made)].flat().forEach((link) => applyRef.current(link));
  }, [steps, queued]);

  const queueConnection = useCallback((made: Made, connect: (made: Made) => Connection | Connection[]) => {
    queue.current = [...queue.current, { made, connect }];
    setQueued((n) => n + 1);
  }, []);

  return { queueConnection };
}
