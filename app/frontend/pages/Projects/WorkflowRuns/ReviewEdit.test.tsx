import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildStepRun } from 'test/factories/stepRun';
import { buildWorkflowRun } from 'test/factories/workflowRun';
import { installFakeWebSocket } from 'test/fakeWebSocket';
import { act, renderAuthedPage, renderPage, screen, userEvent, within } from 'test/renderPage';

import { ApprovalPanel, type EditableAsset } from './ControlStepPanels';
import ShowPage from './ShowPage';

const project = { id: 7, name: 'Orbital Migration' };

const approval = (allowEdit = true, canDecide = true) =>
  buildStepRun({
    canDecide,
    id: 401,
    stepName: 'Sign off',
    stepPosition: 1,
    state: 'waiting_input',
    stepKind: 'approval',
    stepKindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail', allowEdit },
  });

const draft = (overrides: Partial<EditableAsset> = {}): EditableAsset => ({
  stepRunId: 401,
  id: 11,
  name: 'draft.md',
  content: 'Hello team',
  ...overrides,
});

function renderReview(editableAssets: EditableAsset[], runOverrides = {}, allowEdit = true, canDecide = true) {
  renderAuthedPage(<ShowPage />, {
    props: {
      project,
      run: buildWorkflowRun({ stepRuns: [approval(allowEdit, canDecide)], ...runOverrides }),
      assets: [],
      editableAssets,
      cableStream: 'signed-stream',
    },
  });
}

describe('approval panel with editable outputs', () => {
  beforeEach(() => {
    installFakeWebSocket();
  });

  it('lists each editable file with an Edit button', () => {
    renderReview([draft(), draft({ id: 12, name: 'notes.txt' })]);

    const panel = screen.getByRole('region', { name: 'Approval needed' });
    expect(within(panel).getByRole('button', { name: 'Edit draft.md' })).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Edit notes.txt' })).toBeInTheDocument();
  });

  it('posts the corrected text to the edit route when saved', async () => {
    renderReview([draft()]);

    await userEvent.click(screen.getByRole('button', { name: 'Edit draft.md' }));
    const box = screen.getByRole('textbox', { name: 'draft.md' });
    expect(box).toHaveValue('Hello team');
    await userEvent.clear(box);
    await userEvent.type(box, 'Hello all');
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/edit_output',
      { step_run_id: 401, asset_id: 11, content: 'Hello all' },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('shows who edited a file and links to the original', () => {
    renderReview([
      draft({ editedBy: 'Dana Operator', editedAt: '2026-11-25T10:00:00Z', originalUrl: '/api/v1/original' }),
    ]);

    expect(screen.getByText(/Edited by Dana Operator/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Original version' })).toHaveAttribute('href', '/api/v1/original');
  });

  it('shows the refusal inline when the edit is rejected', async () => {
    renderReview([draft()]);
    await userEvent.click(screen.getByRole('button', { name: 'Edit draft.md' }));
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    const options = vi.mocked(router.post).mock.calls.at(-1)?.[2] as { onError: (e: Record<string, string>) => void };
    await act(async () => options.onError({ editOutput: 'This approval was already resolved.' }));

    expect(await screen.findByRole('alert')).toHaveTextContent('This approval was already resolved.');
  });

  it('locks the text once a decision is submitted', async () => {
    renderReview([draft()]);
    await userEvent.click(screen.getByRole('button', { name: 'Edit draft.md' }));
    await userEvent.click(screen.getByRole('button', { name: 'Approve' }));

    expect(screen.getByRole('textbox', { name: 'draft.md' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
  });

  it('offers no editing when the step does not allow it', () => {
    renderReview([draft()], {}, false);

    expect(screen.queryByRole('button', { name: 'Edit draft.md' })).not.toBeInTheDocument();
  });

  it('offers no editing to a viewer who cannot decide', () => {
    renderReview([draft()], { controllableByViewer: false }, true, false);

    expect(screen.queryByRole('button', { name: 'Edit draft.md' })).not.toBeInTheDocument();
  });

  describe('while saving', () => {
    const panel = (asset: EditableAsset, onSaveEdit: React.ComponentProps<typeof ApprovalPanel>['onSaveEdit']) => (
      <ApprovalPanel
        step={approval()}
        now={0}
        canControl
        notYoursNote=""
        loading={false}
        onDecide={vi.fn()}
        editableAssets={[asset]}
        onSaveEdit={onSaveEdit}
      />
    );

    it('sends one request however often Save is clicked until the request finishes', async () => {
      const onSaveEdit = vi.fn();
      renderPage(panel(draft(), onSaveEdit));

      await userEvent.click(screen.getByRole('button', { name: 'Edit draft.md' }));
      await userEvent.click(screen.getByRole('button', { name: 'Save' }));

      expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();
      await userEvent.click(screen.getByRole('button', { name: 'Save' }));
      expect(onSaveEdit).toHaveBeenCalledTimes(1);
    });

    it('keeps the typed text and the refusal when the refused edit comes back with a newer file id', async () => {
      const onSaveEdit = vi.fn();
      const view = renderPage(panel(draft(), onSaveEdit));

      await userEvent.click(screen.getByRole('button', { name: 'Edit draft.md' }));
      const box = screen.getByRole('textbox', { name: 'draft.md' });
      await userEvent.clear(box);
      await userEvent.type(box, 'My careful rewrite');
      await userEvent.click(screen.getByRole('button', { name: 'Save' }));
      const handlers = onSaveEdit.mock.calls[0][2];
      await act(async () => {
        handlers.onError({
          editOutput: 'This output changed since you opened it. Reload and edit the latest version.',
        });
        handlers.onFinish();
      });

      view.rerender(panel(draft({ id: 12, content: 'Someone else edited' }), onSaveEdit));

      expect(screen.getByRole('textbox', { name: 'draft.md' })).toHaveValue('My careful rewrite');
      expect(screen.getByRole('alert')).toHaveTextContent('Reload and edit the latest version.');
    });
  });
});
