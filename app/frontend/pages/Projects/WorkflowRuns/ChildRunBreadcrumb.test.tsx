import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { renderPage, screen } from 'test/renderPage';

import { ChildRunBreadcrumb } from './ChildRunBreadcrumb';

const parent = {
  runId: 40,
  workflowName: 'Weekly digest',
  stepName: 'Build the client report',
  itemIndex: null,
  itemKey: null,
  itemsTotal: null,
};

describe('Projects/WorkflowRuns/ChildRunBreadcrumb', () => {
  it('names the parent run and links back to it', () => {
    renderPage(<ChildRunBreadcrumb parent={parent} basePath="/company/projects/7" />);

    expect(screen.getByRole('navigation', { name: 'Parent run' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Started by Weekly digest (run #40)' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflow_runs/40',
    );
    expect(screen.getByText('at Build the client report')).toBeInTheDocument();
  });

  it('falls back to a plain label when the parent workflow is gone', () => {
    renderPage(<ChildRunBreadcrumb parent={{ ...parent, workflowName: null }} basePath="/company/projects/7" />);

    expect(screen.getByRole('link', { name: 'Started by another workflow (run #40)' })).toBeInTheDocument();
  });

  it('names the item in the breadcrumb', () => {
    renderPage(
      <ChildRunBreadcrumb
        parent={{ ...parent, itemIndex: 2, itemKey: 'Acme', itemsTotal: 25 }}
        basePath="/company/projects/7"
      />,
    );

    expect(screen.getByRole('link', { name: 'Item 3 of 25 (Acme) of Weekly digest run #40' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflow_runs/40',
    );
    expect(screen.getByText('at Build the client report')).toBeInTheDocument();
  });

  it('leaves out a key that is only the position', () => {
    renderPage(
      <ChildRunBreadcrumb
        parent={{ ...parent, itemIndex: 0, itemKey: '0', itemsTotal: 3 }}
        basePath="/company/projects/7"
      />,
    );

    expect(screen.getByRole('link', { name: 'Item 1 of 3 of Weekly digest run #40' })).toBeInTheDocument();
  });
});
