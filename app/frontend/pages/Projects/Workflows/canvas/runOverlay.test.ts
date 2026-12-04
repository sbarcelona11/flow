import { describe, expect, it, vi } from 'vitest';

import { buildWorkflowRunAsset } from 'test/factories/workflowRunAsset';

import { buildOverlay, createOverlayStore, type OverlayStepRun } from './runOverlay';

const stepRun = (overrides: Partial<OverlayStepRun> = {}): OverlayStepRun => ({
  id: 1,
  stepId: 10,
  stepName: 'Draft plan',
  state: 'completed',
  errorMessage: null,
  awaitedReviewers: [],
  startedAt: '2026-12-04T09:00:00Z',
  completedAt: '2026-12-04T09:01:00Z',
  ...overrides,
});

const overlayOf = (stepRuns: OverlayStepRun[], assets = [buildWorkflowRunAsset({ producedByStepRunId: null })]) =>
  buildOverlay({ runId: 7, live: true, stepRuns, assets, drawnStepIds: new Set([10, 20]), stale: false });

describe('Projects/Workflows/canvas/runOverlay', () => {
  it('uses the latest step run of each step and counts its attempts', () => {
    const overlay = overlayOf([
      stepRun({ id: 5, state: 'running', startedAt: '2026-12-04T09:05:00Z', completedAt: null }),
      stepRun({ id: 2, state: 'failed', errorMessage: 'Timed out' }),
      stepRun({ id: 3, stepId: 20, stepName: 'Review', state: 'waiting_input', awaitedReviewers: ['Ana'] }),
    ]);

    expect(overlay).toMatchObject({ runId: 7, live: true, stale: false, gone: [] });
    expect(overlay.byStep.get(10)).toEqual({
      state: 'running',
      attempt: 2,
      errorMessage: null,
      awaitedReviewers: [],
      startedAt: '2026-12-04T09:05:00Z',
      completedAt: null,
      outputs: [],
    });
    expect(overlay.byStep.get(20)).toMatchObject({ state: 'waiting_input', attempt: 1, awaitedReviewers: ['Ana'] });
  });

  it('lists step runs whose step is not drawn as gone', () => {
    const overlay = overlayOf([
      stepRun({ id: 1, stepId: 30, stepName: 'Old step' }),
      stepRun({ id: 2, stepId: 30, stepName: 'Old step' }),
      stepRun({ id: 3, stepId: null, stepName: 'Deleted step' }),
      stepRun({ id: 4 }),
    ]);

    expect(overlay.gone).toEqual(['Old step', 'Deleted step']);
    expect([...overlay.byStep.keys()]).toEqual([10]);
  });

  it("attaches only the latest attempt's assets to the step", () => {
    const first = buildWorkflowRunAsset({ id: 1, name: 'plan.md', producedByStepRunId: 2 });
    const latest = buildWorkflowRunAsset({ id: 2, name: 'plan.md', producedByStepRunId: 5 });
    const other = buildWorkflowRunAsset({ id: 3, name: 'review.md', producedByStepRunId: 6 });

    const overlay = overlayOf([stepRun({ id: 5 }), stepRun({ id: 2, state: 'failed' })], [first, latest, other]);

    expect(overlay.byStep.get(10)?.outputs).toEqual([latest]);
  });

  it('tells set subscribers of every set, before the steps that changed', () => {
    const store = createOverlayStore();
    const heard: string[] = [];
    store.subscribe(10, () => heard.push(`step ${store.get(10)?.state}`));
    const stop = store.subscribeSet(() => heard.push(`set ${store.overlay()?.runId ?? 'none'}`));

    store.set(overlayOf([]));
    store.set(overlayOf([stepRun()]));
    stop();
    store.set(null);

    expect(heard).toEqual(['set 7', 'set 7', 'step completed', 'step undefined']);
  });

  it('notifies only the steps whose state changed', () => {
    const store = createOverlayStore();
    const runs = [stepRun({ id: 1, state: 'running', completedAt: null }), stepRun({ id: 2, stepId: 20 })];
    store.set(overlayOf(runs));
    const plan = vi.fn();
    const review = vi.fn();
    store.subscribe(10, plan);
    const stop = store.subscribe(20, review);
    const kept = store.get(20);

    store.set(overlayOf([stepRun({ id: 1 }), stepRun({ id: 2, stepId: 20 })]));
    expect(plan).toHaveBeenCalledTimes(1);
    expect(review).not.toHaveBeenCalled();
    expect(store.get(20)).toBe(kept);
    expect(store.get(10)?.state).toBe('completed');

    store.set(
      overlayOf(
        [stepRun({ id: 1 }), stepRun({ id: 2, stepId: 20 })],
        [buildWorkflowRunAsset({ producedByStepRunId: 2 })],
      ),
    );
    expect(plan).toHaveBeenCalledTimes(1);
    expect(review).toHaveBeenCalledTimes(1);

    stop();
    store.set(null);
    expect(plan).toHaveBeenCalledTimes(2);
    expect(review).toHaveBeenCalledTimes(1);
    expect(store.get(10)).toBeUndefined();
    expect(store.overlay()).toBeNull();
  });
});
