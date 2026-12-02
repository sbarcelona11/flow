import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { renderPage, screen, within } from 'test/renderPage';

import { LoopItemsPanel } from './LoopItemsPanel';

const path = (id: number) => `/company/projects/7/workflow_runs/${id}`;

const summary = {
  total: 25,
  completed: 12,
  failed: 1,
  running: 2,
  waiting: 3,
  notStarted: 7,
  cancelled: 0,
  items: [
    { index: 0, key: '0', status: 'completed' as const, runId: 41, runPath: path(41) },
    { index: 1, key: 'Acme', status: 'failed' as const, runId: 42, runPath: path(42) },
    { index: 2, key: 'Globex', status: 'waiting' as const, runId: 43, runPath: path(43) },
    { index: 3, key: 'Initech', status: 'running' as const, runId: 44, runPath: path(44) },
    { index: 4, key: '4', status: 'not_started' as const, runId: null, runPath: null },
  ],
};

describe('Projects/WorkflowRuns/LoopItemsPanel', () => {
  it('shows item counts, waiting approvals and the item table', () => {
    renderPage(<LoopItemsPanel summary={summary} />);

    expect(screen.getByRole('status')).toHaveTextContent('12 done · 1 failed · 2 running · 3 waiting · 7 not started');
    expect(screen.getByText('3 of 25 approvals waiting')).toBeInTheDocument();
    expect(
      within(screen.getByRole('list', { name: 'Approvals waiting' })).getByRole('link', {
        name: 'Review item 3 (Globex)',
      }),
    ).toHaveAttribute('href', path(43));

    expect(within(screen.getByRole('list', { name: 'Approvals waiting' })).getAllByRole('link')).toHaveLength(1);

    const table = screen.getByRole('table', { name: 'Items' });
    expect(
      within(table)
        .getAllByRole('columnheader')
        .map((cell) => cell.textContent),
    ).toEqual(['Item', 'Status', 'Run']);
    const rows = within(table).getAllByRole('row').slice(1);
    expect(
      rows.map((row) =>
        within(row)
          .getAllByRole('cell')
          .map((cell) => cell.textContent),
      ),
    ).toEqual([
      ['Item 1', 'Done', 'Run #41'],
      ['Item 2 (Acme)', 'Failed', 'Run #42'],
      ['Item 3 (Globex)', 'Waiting for approval', 'Run #43'],
      ['Item 4 (Initech)', 'Running', 'Run #44'],
      ['Item 5', 'Not started', '—'],
    ]);
    expect(screen.getByRole('link', { name: 'Run of item 2 (Acme)' })).toHaveAttribute('href', path(42));
    expect(screen.getByRole('link', { name: 'Run of item 1' })).toHaveAttribute('href', path(41));
    expect(screen.queryByRole('link', { name: /Outputs/ })).not.toBeInTheDocument();
  });

  it('says nothing about approvals when none wait, and counts cancelled items', () => {
    renderPage(
      <LoopItemsPanel
        summary={{
          ...summary,
          waiting: 0,
          cancelled: 2,
          items: summary.items.filter((item) => item.status !== 'waiting'),
        }}
      />,
    );

    expect(screen.queryByText(/approvals waiting/)).not.toBeInTheDocument();
    expect(screen.getByRole('status')).toHaveTextContent(
      '12 done · 1 failed · 2 running · 7 not started · 2 cancelled',
    );
  });

  it('says there are no items for an empty list', () => {
    renderPage(
      <LoopItemsPanel
        summary={{ ...summary, total: 0, completed: 0, failed: 0, running: 0, waiting: 0, notStarted: 0, items: [] }}
      />,
    );

    expect(screen.getByRole('status')).toHaveTextContent('No items');
    expect(screen.queryByRole('table')).not.toBeInTheDocument();
  });
});
