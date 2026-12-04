import type { RunOverlayStep, WorkflowRunAsset } from '@/types/generated';

export type StepRunState = RunOverlayStep['state'];

export const STATE_WORDS: Record<StepRunState, string> = {
  pending: 'Pending',
  running: 'Running',
  waiting_input: 'Waiting',
  suspended: 'Paused',
  completed: 'Completed',
  failed: 'Failed',
  skipped: 'Skipped',
  cancelled: 'Cancelled',
};

/** The id of a node's hidden run-state text, which its React Flow wrapper names in `aria-describedby`. */
export const runStateDescriptionId = (rfId: string, nodeId: string) => `run-state-${rfId}-${nodeId}`;

export interface OverlayStepRun {
  id: number;
  stepId: number | null;
  stepName: string;
  state: StepRunState;
  errorMessage: string | null;
  awaitedReviewers: string[];
  startedAt: string | null;
  completedAt: string | null;
}

export interface StepOverlay {
  state: StepRunState;
  /** How many times the step ran in this run, the latest included. */
  attempt: number;
  errorMessage: string | null;
  awaitedReviewers: string[];
  startedAt: string | null;
  completedAt: string | null;
  outputs: WorkflowRunAsset[];
}

export interface Overlay {
  runId: number;
  live: boolean;
  stale: boolean;
  byStep: Map<number, StepOverlay>;
  /** Names of steps that ran but are not on the canvas. */
  gone: string[];
}

export function buildOverlay(input: {
  runId: number;
  live: boolean;
  stepRuns: OverlayStepRun[];
  assets: WorkflowRunAsset[];
  drawnStepIds: Set<number>;
  stale: boolean;
}): Overlay {
  const runsByStep = new Map<number, OverlayStepRun[]>();
  const gone = new Set<string>();
  for (const run of input.stepRuns) {
    if (run.stepId === null || !input.drawnStepIds.has(run.stepId)) {
      gone.add(run.stepName);
      continue;
    }
    runsByStep.set(run.stepId, [...(runsByStep.get(run.stepId) ?? []), run]);
  }

  const byStep = new Map<number, StepOverlay>();
  for (const [stepId, runs] of runsByStep) {
    const latest = runs.reduce((a, b) => (b.id > a.id ? b : a));
    byStep.set(stepId, {
      state: latest.state,
      attempt: runs.length,
      errorMessage: latest.errorMessage,
      awaitedReviewers: latest.awaitedReviewers,
      startedAt: latest.startedAt,
      completedAt: latest.completedAt,
      outputs: input.assets.filter((asset) => asset.producedByStepRunId === latest.id),
    });
  }
  return { runId: input.runId, live: input.live, stale: input.stale, byStep, gone: [...gone] };
}

const sameList = <T>(a: T[], b: T[]) => a.length === b.length && a.every((item, i) => item === b[i]);

function sameStep(a: StepOverlay | undefined, b: StepOverlay | undefined): boolean {
  if (!a || !b) return a === b;
  return (
    a.state === b.state &&
    a.attempt === b.attempt &&
    a.errorMessage === b.errorMessage &&
    a.startedAt === b.startedAt &&
    a.completedAt === b.completedAt &&
    sameList(a.awaitedReviewers, b.awaitedReviewers) &&
    sameList(
      a.outputs.map((asset) => asset.id),
      b.outputs.map((asset) => asset.id),
    )
  );
}

export type OverlayStore = ReturnType<typeof createOverlayStore>;

/** Holds the overlay outside React; an unchanged step keeps its object, so its subscribers see no change. */
export function createOverlayStore() {
  let current: Overlay | null = null;
  const listeners = new Map<number, Set<() => void>>();
  const setListeners = new Set<() => void>();

  return {
    set(overlay: Overlay | null) {
      const before = current?.byStep ?? new Map<number, StepOverlay>();
      const byStep = new Map<number, StepOverlay>();
      const changed: number[] = [];
      for (const [stepId, step] of overlay?.byStep ?? []) {
        const kept = before.get(stepId);
        if (kept && sameStep(kept, step)) byStep.set(stepId, kept);
        else {
          byStep.set(stepId, step);
          changed.push(stepId);
        }
      }
      for (const stepId of before.keys()) if (!byStep.has(stepId)) changed.push(stepId);

      current = overlay && { ...overlay, byStep };
      setListeners.forEach((listener) => listener());
      for (const stepId of changed) listeners.get(stepId)?.forEach((listener) => listener());
    },
    get: (stepId: number): StepOverlay | undefined => current?.byStep.get(stepId),
    subscribe(stepId: number, listener: () => void) {
      const set = listeners.get(stepId) ?? new Set();
      set.add(listener);
      listeners.set(stepId, set);
      return () => {
        set.delete(listener);
        if (set.size === 0) listeners.delete(stepId);
      };
    },
    /** Called on every `set`, before the steps that changed; a new run can change no step. */
    subscribeSet(listener: () => void) {
      setListeners.add(listener);
      return () => {
        setListeners.delete(listener);
      };
    },
    overlay: (): Overlay | null => current,
  };
}
