import type { RecentRun, RunOverlay, RunOverlayStep } from '@/types/generated';

export const buildRecentRun = (overrides: Partial<RecentRun> = {}): RecentRun => ({
  id: 12,
  state: 'completed',
  createdAt: '2026-12-04T09:00:00Z',
  draftTest: false,
  ...overrides,
});

export const buildRunOverlayStep = (overrides: Partial<RunOverlayStep> = {}): RunOverlayStep => ({
  id: 101,
  canvasStepId: 1,
  stepName: 'Draft spec',
  state: 'completed',
  errorMessage: null,
  awaitedReviewers: null,
  startedAt: '2026-12-04T09:00:00Z',
  completedAt: '2026-12-04T09:01:00Z',
  ...overrides,
});

export const buildRunOverlay = (
  overrides: Partial<Omit<RunOverlay, 'run'>> & { run?: Partial<RunOverlay['run']> } = {},
): RunOverlay => {
  const { run, ...rest } = overrides;
  return {
    stepRuns: [buildRunOverlayStep()],
    assets: [],
    cableStream: 'signed-run-stream',
    ...rest,
    run: {
      id: 12,
      state: 'completed',
      live: false,
      draftTest: false,
      workflowVersionNumbers: [1],
      ranCurrentVersion: true,
      ...run,
    },
  };
};
