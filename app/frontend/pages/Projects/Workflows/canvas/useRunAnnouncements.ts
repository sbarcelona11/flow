import { useEffect, useRef } from 'react';

import type { Step } from '@/types/generated';

import { type OverlayStore, STATE_WORDS } from './runOverlay';

/**
 * Says each step's new run state once per step and state. The states a run already has when it is first shown are
 * not said, and the changes of one update are said together, since the live region keeps only its last message.
 */
export function useRunAnnouncements(store: OverlayStore | undefined, steps: Step[], say: (message: string) => void) {
  const names = useRef(new Map<number, string>());
  useEffect(() => {
    names.current = new Map(steps.map((step) => [step.id, step.name]));
  });
  const heard = useRef<{ runId: number | null; keys: Set<string> }>({ runId: null, keys: new Set() });
  const ids = steps.map((step) => step.id).join(',');

  useEffect(() => {
    if (!store) return;
    const stepIds = ids === '' ? [] : ids.split(',').map(Number);
    const keyOf = (stepId: number) => {
      const run = store.get(stepId);
      return run ? `${stepId}:${run.state}` : null;
    };
    const newRun = () => {
      const runId = store.overlay()?.runId ?? null;
      if (runId === heard.current.runId) return false;
      const keys = stepIds.map(keyOf).filter((key): key is string => key !== null);
      heard.current = { runId, keys: new Set(keys) };
      return true;
    };
    newRun();

    let active = true;
    let queued: string[] = [];
    const flush = () => {
      const message = queued.join('. ');
      queued = [];
      if (active) say(message);
    };
    const stopSet = store.subscribeSet(newRun);
    const stops = stepIds.map((stepId) =>
      store.subscribe(stepId, () => {
        const run = store.get(stepId);
        const key = keyOf(stepId);
        if (!run || !key || heard.current.keys.has(key)) return;
        heard.current.keys.add(key);
        if (queued.length === 0) queueMicrotask(flush);
        queued.push(`${names.current.get(stepId) ?? 'A step'}: ${STATE_WORDS[run.state]}`);
      }),
    );
    return () => {
      active = false;
      stopSet();
      stops.forEach((stop) => stop());
    };
  }, [store, ids, say]);
}
