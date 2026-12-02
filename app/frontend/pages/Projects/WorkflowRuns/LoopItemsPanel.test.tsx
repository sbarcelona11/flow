import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { act, renderPage, screen, userEvent, within } from 'test/renderPage';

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

describe('Projects/WorkflowRuns/LoopItemsPanel review approvals', () => {
  const entry = (index: number, overrides = {}) => ({
    index,
    key: ['Acme', 'Globex', 'Initech'][index],
    childRunId: 50 + index,
    childRunPath: path(50 + index),
    approvalStepRunId: 900 + index,
    stepName: 'Sign off',
    canDecide: true,
    refusal: null,
    token: `token-${index}`,
    preview: [{ name: 'draft.md', kind: 'text' as const, excerpt: `Hello ${index}`, imageUrl: null }],
    ...overrides,
  });

  const submitPath = '/company/projects/7/workflow_runs/42/approve_items';

  const renderReview = (entries: ReturnType<typeof entry>[]) =>
    renderPage(<LoopItemsPanel summary={summary} review={{ stepRunId: 77, entries, submitPath }} />);

  const section = () => screen.getByRole('region', { name: 'Review approvals' });

  beforeEach(() => {
    vi.mocked(router.post).mockClear();
  });

  it('lists each approval with its preview and a link to its run', () => {
    renderReview([entry(0), entry(1)]);

    expect(within(section()).getByText('Hello 0')).toBeInTheDocument();
    expect(within(section()).getByText('Hello 1')).toBeInTheDocument();
    expect(within(section()).getByRole('link', { name: 'Open run of Item 2 (Globex)' })).toHaveAttribute(
      'href',
      path(51),
    );
    expect(within(within(section()).getByRole('list')).getAllByRole('listitem')).toHaveLength(2);
    expect(within(section()).getAllByRole('checkbox')).toHaveLength(2);
  });

  it('replaces the plain list of approvals waiting while the review rows carry the links', () => {
    renderReview([entry(0)]);

    expect(screen.queryByRole('list', { name: 'Approvals waiting' })).not.toBeInTheDocument();
    expect(screen.getByText('3 of 25 approvals waiting')).toBeInTheDocument();
  });

  it('shows no section without approvals to review', () => {
    renderReview([]);

    expect(screen.queryByRole('region', { name: 'Review approvals' })).not.toBeInTheDocument();
    expect(screen.getByRole('list', { name: 'Approvals waiting' })).toBeInTheDocument();
  });

  it('shows no section once no approval waits, whatever the list still holds', () => {
    renderPage(
      <LoopItemsPanel
        summary={{ ...summary, waiting: 0 }}
        review={{ stepRunId: 77, entries: [entry(0)], submitPath }}
      />,
    );

    expect(screen.queryByRole('region', { name: 'Review approvals' })).not.toBeInTheDocument();
  });

  it('ticks the rows the viewer can decide, and disables the others with the reason', () => {
    renderReview([entry(0), entry(1, { canDecide: false, refusal: 'Only Dana can decide this.' })]);

    expect(screen.getByRole('checkbox', { name: 'Item 1 (Acme) · Sign off' })).toBeChecked();
    const refused = screen.getByRole('checkbox', { name: 'Item 2 (Globex) · Sign off' });
    expect(refused).toBeDisabled();
    expect(refused).not.toBeChecked();
    expect(refused).toHaveAccessibleDescription('Only Dana can decide this.');
    expect(screen.getByRole('checkbox', { name: 'Item 1 (Acme) · Sign off' })).not.toHaveAccessibleDescription();
    expect(screen.getByRole('button', { name: 'Approve 1 selected' })).toBeEnabled();
  });

  it('counts the selection in the button and disables it at zero', async () => {
    renderReview([entry(0), entry(1)]);

    expect(screen.getByRole('button', { name: 'Approve 2 selected' })).toBeEnabled();
    await userEvent.click(screen.getByRole('checkbox', { name: 'Item 1 (Acme) · Sign off' }));
    expect(screen.getByRole('button', { name: 'Approve 1 selected' })).toBeEnabled();
    await userEvent.click(screen.getByRole('checkbox', { name: 'Item 2 (Globex) · Sign off' }));
    expect(screen.getByRole('button', { name: 'Approve 0 selected' })).toBeDisabled();
  });

  it('selects every row the viewer can decide, and no other', async () => {
    renderReview([entry(0), entry(1, { canDecide: false, refusal: 'No.' }), entry(2)]);
    await userEvent.click(screen.getByRole('checkbox', { name: 'Item 1 (Acme) · Sign off' }));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Item 3 (Initech) · Sign off' }));

    await userEvent.click(screen.getByRole('button', { name: 'Select all I can decide' }));

    expect(screen.getByRole('checkbox', { name: 'Item 1 (Acme) · Sign off' })).toBeChecked();
    expect(screen.getByRole('checkbox', { name: 'Item 2 (Globex) · Sign off' })).not.toBeChecked();
    expect(screen.getByRole('checkbox', { name: 'Item 3 (Initech) · Sign off' })).toBeChecked();
    expect(screen.getByRole('button', { name: 'Approve 2 selected' })).toBeEnabled();
  });

  it('posts only the ticked items with their tokens', async () => {
    renderReview([entry(0), entry(1), entry(2, { canDecide: false, refusal: 'No.' })]);
    await userEvent.click(screen.getByRole('checkbox', { name: 'Item 1 (Acme) · Sign off' }));

    await userEvent.click(screen.getByRole('button', { name: 'Approve 1 selected' }));

    expect(router.post).toHaveBeenCalledWith(
      submitPath,
      { step_run_id: 77, items: [{ approval_step_run_id: 901, token: 'token-1' }] },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('shows an image preview small and lazily loaded, and a file by its name', () => {
    renderReview([
      entry(0, {
        preview: [
          { name: 'cover.png', kind: 'image' as const, excerpt: null, imageUrl: '/api/v1/assets/5/download' },
          { name: 'data.bin', kind: 'file' as const, excerpt: null, imageUrl: null },
        ],
      }),
    ]);

    const image = within(section()).getByRole('img', { name: 'cover.png of Item 1 (Acme)' });
    expect(image).toHaveAttribute('src', '/api/v1/assets/5/download');
    expect(image).toHaveAttribute('loading', 'lazy');
    expect(image).toHaveStyle({ maxWidth: '240px', maxHeight: '160px' });
    expect(within(section()).getByText('data.bin')).toBeInTheDocument();
  });

  it('does not post a row that has gone from the list', async () => {
    const { rerender } = renderReview([entry(0), entry(1)]);
    rerender(<LoopItemsPanel summary={summary} review={{ stepRunId: 77, entries: [entry(1)], submitPath }} />);

    await userEvent.click(screen.getByRole('button', { name: 'Approve 1 selected' }));

    expect(router.post).toHaveBeenCalledWith(
      submitPath,
      { step_run_id: 77, items: [{ approval_step_run_id: 901, token: 'token-1' }] },
      expect.anything(),
    );
  });

  it('disables the button while the request is in flight', async () => {
    renderReview([entry(0)]);

    await userEvent.click(screen.getByRole('button', { name: 'Approve 1 selected' }));
    expect(screen.getByRole('button', { name: 'Approve 1 selected' })).toBeDisabled();

    const options = vi.mocked(router.post).mock.calls.at(-1)?.[2] as { onFinish: () => void };
    await act(async () => options.onFinish());
    expect(screen.getByRole('button', { name: 'Approve 1 selected' })).toBeEnabled();
  });
});
