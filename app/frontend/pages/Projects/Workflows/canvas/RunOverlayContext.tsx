import { createContext, useCallback, useContext, useMemo, useSyncExternalStore } from 'react';

import type { OverlayStore, StepOverlay, StepRunState } from './runOverlay';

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

/** The run state of each of several steps, in order; the caller re-renders only when one of them changes state. */
export function useStepStates(stepIds: readonly number[]): (StepRunState | undefined)[] {
  const store = useContext(RunOverlayContext);
  const key = stepIds.join(',');
  const subscribe = useCallback(
    (listener: () => void) => {
      if (!store || key === '') return noSubscription();
      const stops = key.split(',').map((id) => store.subscribe(Number(id), listener));
      return () => stops.forEach((stop) => stop());
    },
    [store, key],
  );
  const read = () =>
    key === ''
      ? ''
      : key
          .split(',')
          .map((id) => store?.get(Number(id))?.state ?? '')
          .join(',');
  const states = useSyncExternalStore(subscribe, read, read);
  return useMemo(
    () => (key === '' ? [] : states.split(',').map((state) => (state === '' ? undefined : (state as StepRunState)))),
    [key, states],
  );
}
