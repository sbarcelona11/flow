import '@testing-library/jest-dom/vitest';
import { act } from 'react';
import { describe, expect, it } from 'vitest';

import { renderPage, screen } from 'test/renderPage';

import { buildOverlay, createOverlayStore, type OverlayStepRun } from './runOverlay';
import { RunOverlayContext, useStepRun } from './RunOverlayContext';

const stepRun = (id: number, stepId: number, state: OverlayStepRun['state']): OverlayStepRun => ({
  id,
  stepId,
  stepName: `Step ${stepId}`,
  state,
  errorMessage: null,
  awaitedReviewers: [],
  startedAt: null,
  completedAt: null,
});

const overlayOf = (stepRuns: OverlayStepRun[]) =>
  buildOverlay({ runId: 1, live: true, stepRuns, assets: [], drawnStepIds: new Set([10, 20]), stale: false });

describe('Projects/Workflows/canvas/RunOverlayContext', () => {
  it('re-renders only the node whose step changed', () => {
    const renders = new Map<number, number>();
    function Node({ stepId }: { stepId: number }) {
      const run = useStepRun(stepId);
      renders.set(stepId, (renders.get(stepId) ?? 0) + 1);
      return <p>{`Step ${stepId}: ${run?.state ?? 'none'}`}</p>;
    }
    const store = createOverlayStore();
    store.set(overlayOf([stepRun(1, 10, 'running'), stepRun(2, 20, 'pending')]));
    renderPage(
      <RunOverlayContext.Provider value={store}>
        <Node stepId={10} />
        <Node stepId={20} />
      </RunOverlayContext.Provider>,
    );

    act(() => store.set(overlayOf([stepRun(1, 10, 'completed'), stepRun(2, 20, 'pending')])));

    expect(screen.getByText('Step 10: completed')).toBeInTheDocument();
    expect(screen.getByText('Step 20: pending')).toBeInTheDocument();
    expect(renders).toEqual(
      new Map([
        [10, 2],
        [20, 1],
      ]),
    );
  });

  it('reads no run without a store', () => {
    function Node() {
      return <p>{useStepRun(10)?.state ?? 'none'}</p>;
    }
    renderPage(<Node />);

    expect(screen.getByText('none')).toBeInTheDocument();
  });
});
