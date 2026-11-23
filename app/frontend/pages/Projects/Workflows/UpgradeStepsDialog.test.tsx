import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { buildBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import { UpgradeStepsDialog } from './UpgradeStepsDialog';

const DIFF = 'GET /api/v1/projects/7/blocks/diff';
const MOVE = 'POST /api/v1/projects/7/workflows/3/step_upgrades';

const action = (id: number, name: string, block: string, overrides = {}) =>
  buildStep({ id, name, kind: 'action', kindConfig: { target: 'rest_operation', block }, ...overrides });

const blocks = [buildBlock({ key: 'acme/items@1' }), buildBlock({ key: 'acme/items@2', label: 'Items' })];

const diff = {
  breaking: true,
  changes: [
    { kind: 'out_removed', name: 'items', from: 'aixle/string@1', to: null, breaking: true },
    { kind: 'setting_added', name: 'limit', from: null, to: null, breaking: false },
  ],
};

function renderDialog(steps = [action(1, 'List items', 'acme/items@1'), action(2, 'Other', 'acme/other@1')]) {
  const onMoved = vi.fn();
  const onClose = vi.fn();
  renderPage(
    <UpgradeStepsDialog
      projectId={7}
      workflowId={3}
      baseVersion={4}
      steps={steps}
      blocks={blocks}
      initialStepId={1}
      onMoved={onMoved}
      onClose={onClose}
    />,
  );
  return { onMoved, onClose };
}

describe('Projects/Workflows/UpgradeStepsDialog', () => {
  it('lists the steps on an older version with what changes, and moves the chosen ones', async () => {
    const moved = { workflow: { id: 3 }, steps: [], currentVersionNumber: 5, issues: [] };
    const fetch = answerFetch({ [DIFF]: diff, [MOVE]: moved });
    const { onMoved } = renderDialog();

    expect(await screen.findByRole('checkbox', { name: /List items/ })).toBeChecked();
    expect(screen.queryByRole('checkbox', { name: /Other/ })).not.toBeInTheDocument();
    expect(await screen.findByText(/Output items is removed/)).toBeInTheDocument();
    expect(screen.getByText(/Setting limit is added/)).toBeInTheDocument();
    expect(fetch).toHaveBeenCalledWith(
      expect.stringContaining('from=acme%2Fitems%401&to=acme%2Fitems%402'),
      expect.anything(),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Move 1 step to the new version' }));

    await waitFor(() => expect(onMoved).toHaveBeenCalledWith(moved));
    const post = fetch.mock.calls.find(([, init]) => init?.method === 'POST')!;
    expect(JSON.parse(String(post[1]?.body))).toEqual({ stepIds: [1], toRef: 'acme/items@2', baseVersion: 4 });
  });

  it("shows the API's refusals in its own words and moves nothing", async () => {
    answerFetch({
      [DIFF]: diff,
      [MOVE]: jsonResponse({ refusals: ['List items: query is not one of its settings'] }, 422),
    });
    const { onMoved } = renderDialog();

    await userEvent.click(await screen.findByRole('button', { name: 'Move 1 step to the new version' }));

    expect(await screen.findByRole('alert')).toHaveTextContent('List items: query is not one of its settings');
    expect(onMoved).not.toHaveBeenCalled();
  });

  it('leaves a step of a block group out and says why', async () => {
    answerFetch({ [DIFF]: diff });
    renderDialog([
      action(1, 'List items', 'acme/items@1'),
      action(2, 'Grouped', 'acme/items@1', { composite: { ref: 'acme/flow@1', instance: 'i', node: 'n' } }),
    ]);

    expect(await screen.findByRole('checkbox', { name: /List items/ })).toBeInTheDocument();
    expect(screen.queryByRole('checkbox', { name: /Grouped/ })).not.toBeInTheDocument();
    expect(screen.getByText(/can't be moved yet/)).toHaveTextContent('Grouped');
  });
});
