import '@testing-library/jest-dom/vitest';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { buildOverlay, createOverlayStore, type OverlayStepRun } from './runOverlay';
import { RunOverlayContext } from './RunOverlayContext';
import { RunStateStrip } from './RunStateStrip';

const stepRun = (overrides: Partial<OverlayStepRun> = {}): OverlayStepRun => ({
  id: 1,
  stepId: 10,
  stepName: 'Draft plan',
  state: 'completed',
  errorMessage: null,
  awaitedReviewers: [],
  startedAt: null,
  completedAt: null,
  ...overrides,
});

function showStrip(stepRuns: OverlayStepRun[]) {
  const store = createOverlayStore();
  store.set(buildOverlay({ runId: 7, live: true, stepRuns, assets: [], drawnStepIds: new Set([10]), stale: false }));
  renderPage(
    <RunOverlayContext.Provider value={store}>
      <RunStateStrip stepId={10} stepName="Draft plan" />
    </RunOverlayContext.Provider>,
  );
  return screen.queryByRole('group', { name: 'Run state of Draft plan' });
}

function showStripOf(stepRuns: OverlayStepRun[]): HTMLElement {
  showStrip(stepRuns);
  return screen.getByRole('group', { name: 'Run state of Draft plan' });
}

describe('Projects/Workflows/canvas/RunStateStrip', () => {
  afterEach(() => vi.restoreAllMocks());

  it.each([
    ['pending', 'Pending', 'pending'],
    ['running', 'Running', 'running'],
    ['waiting_input', 'Waiting', 'waiting'],
    ['suspended', 'Paused', 'paused'],
    ['completed', 'Completed', 'completed'],
    ['failed', 'Failed', 'failed'],
    ['skipped', 'Skipped', 'skipped'],
    ['cancelled', 'Cancelled', 'cancelled'],
  ] as const)('shows each state as icon and word: %s', (state, word, icon) => {
    const strip = showStripOf([stepRun({ state })]);

    expect(strip).toHaveTextContent(new RegExp(`^${word}$`));
    expect(strip).toHaveAttribute('data-state', state);
    expect(within(strip).getByTestId('run-state-icon')).toHaveAttribute('data-icon', icon);
  });

  it('adds attempt n after a retry', () => {
    const strip = showStripOf([stepRun({ id: 1, state: 'failed' }), stepRun({ id: 2, state: 'running' })]);

    expect(strip).toHaveTextContent(/^Running · attempt 2$/);
  });

  it('opens the error of a failed step from the strip', async () => {
    const strip = showStripOf([stepRun({ state: 'failed', errorMessage: 'The CRM answered 500' })]);

    await userEvent.click(within(strip).getByRole('button', { name: 'Show the error of Draft plan' }));

    expect(await screen.findByRole('dialog')).toHaveTextContent('The CRM answered 500');
  });

  it('offers no error button when a failed step has no message', () => {
    const strip = showStripOf([stepRun({ state: 'failed' })]);

    expect(within(strip).queryByRole('button')).not.toBeInTheDocument();
  });

  it('says who an approval is waiting for', () => {
    const strip = showStripOf([stepRun({ state: 'waiting_input', awaitedReviewers: ['Ana', 'Ben'] })]);

    expect(strip).toHaveTextContent(/^Waiting for Ana, Ben$/);
  });

  it('pulses while running', () => {
    expect(showStripOf([stepRun({ state: 'running' })])).toHaveAttribute('data-motion', 'pulse');
  });

  it('does not pulse under reduced motion', () => {
    vi.spyOn(window, 'matchMedia').mockImplementation((query: string) => ({
      matches: query.includes('prefers-reduced-motion: reduce'),
      media: query,
      onchange: null,
      addListener: vi.fn(),
      removeListener: vi.fn(),
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      dispatchEvent: vi.fn(),
    }));

    expect(showStripOf([stepRun({ state: 'running' })])).toHaveAttribute('data-motion', 'still');
  });

  it('draws no strip for a step the run has not reached', () => {
    expect(showStrip([stepRun({ stepId: 20 })])).not.toBeInTheDocument();
  });
});
