import { createContext, useCallback, useContext, useSyncExternalStore } from 'react';

import type { OverlayStore, StepOverlay } from './runOverlay';

export const RunOverlayContext = createContext<OverlayStore | null>(null);

const noSubscription = () => () => {};

/** The run state of one step; the calling component re-renders only when that step's state changes. */
export function useStepRun(stepId: number): StepOverlay | undefined {
  const store = useContext(RunOverlayContext);
  const subscribe = useCallback(
    (listener: () => void) => (store ? store.subscribe(stepId, listener) : noSubscription()),
    [store, stepId],
  );
  const read = () => store?.get(stepId);
  return useSyncExternalStore(subscribe, read, read);
}
