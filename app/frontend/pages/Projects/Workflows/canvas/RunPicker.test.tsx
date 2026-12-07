import { describe, expect, it, vi } from 'vitest';

import { buildRecentRun } from 'test/factories/runOverlay';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { formatDateTimeShort } from 'shared/lib/formatDate';

import { RunPicker } from './RunPicker';

const runs = [
  buildRecentRun({ id: 14, state: 'waiting_input', draftTest: true, createdAt: '2026-12-04T10:00:00Z' }),
  buildRecentRun({ id: 13, state: 'failed', createdAt: '2026-12-04T09:30:00Z' }),
  buildRecentRun({ id: 12, state: 'completed', createdAt: '2026-12-04T09:00:00Z' }),
];

describe('Projects/Workflows/canvas/RunPicker', () => {
  it('names the shown run, no run, or a run that was not found', () => {
    const { rerender } = renderPage(<RunPicker recentRuns={runs} shownRunId={13} notFound={false} onPick={vi.fn()} />);
    expect(screen.getByRole('button', { name: 'Showing run #13 ▾' })).toBeInTheDocument();

    rerender(<RunPicker recentRuns={runs} shownRunId={null} notFound={false} onPick={vi.fn()} />);
    expect(screen.getByRole('button', { name: 'No run shown ▾' })).toBeInTheDocument();

    rerender(<RunPicker recentRuns={runs} shownRunId={null} notFound onPick={vi.fn()} />);
    expect(screen.getByRole('button', { name: 'Run not found ▾' })).toBeInTheDocument();
  });

  it('says so when the shown run is a draft test run', () => {
    renderPage(<RunPicker recentRuns={runs} shownRunId={14} shownIsTest notFound={false} onPick={vi.fn()} />);

    expect(screen.getByRole('button', { name: 'Showing test run #14 ▾' })).toBeInTheDocument();
  });

  it('offers the latest run of any kind, the latest test run, the recent runs and no run', async () => {
    const onPick = vi.fn();
    renderPage(<RunPicker recentRuns={runs} shownRunId={13} notFound={false} onPick={onPick} />);

    await userEvent.click(screen.getByRole('button', { name: 'Showing run #13 ▾' }));
    expect(screen.getAllByRole('menuitem').map((item) => item.textContent)).toEqual([
      'Latest run',
      'Latest test run',
      `#14 · waiting input · ${formatDateTimeShort('2026-12-04T10:00:00Z')}`,
      `#13 · failed · ${formatDateTimeShort('2026-12-04T09:30:00Z')}`,
      `#12 · completed · ${formatDateTimeShort('2026-12-04T09:00:00Z')}`,
      "Don't show a run",
    ]);

    await userEvent.click(screen.getByRole('menuitem', { name: 'Latest run' }));
    await userEvent.click(screen.getByRole('button', { name: 'Showing run #13 ▾' }));
    await userEvent.click(screen.getByRole('menuitem', { name: 'Latest test run' }));
    await userEvent.click(screen.getByRole('button', { name: 'Showing run #13 ▾' }));
    await userEvent.click(screen.getByRole('menuitem', { name: /^#12 · completed/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Showing run #13 ▾' }));
    await userEvent.click(screen.getByRole('menuitem', { name: "Don't show a run" }));

    expect(onPick.mock.calls).toEqual([[14], [14], [12], ['none']]);
  });

  it('leaves out the latest test run when there is none, and offers only no run without runs', async () => {
    const { rerender } = renderPage(
      <RunPicker recentRuns={runs.slice(1)} shownRunId={13} notFound={false} onPick={vi.fn()} />,
    );
    await userEvent.click(screen.getByRole('button', { name: 'Showing run #13 ▾' }));
    expect(screen.queryByRole('menuitem', { name: 'Latest test run' })).not.toBeInTheDocument();
    await userEvent.keyboard('{Escape}');

    rerender(<RunPicker recentRuns={[]} shownRunId={null} notFound={false} onPick={vi.fn()} />);
    await userEvent.click(screen.getByRole('button', { name: 'No run shown ▾' }));
    expect(screen.getAllByRole('menuitem').map((item) => item.textContent)).toEqual(["Don't show a run"]);
  });
});
