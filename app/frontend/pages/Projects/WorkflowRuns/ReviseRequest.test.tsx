import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildStepRun } from 'test/factories/stepRun';
import { buildWorkflowRun } from 'test/factories/workflowRun';
import { installFakeWebSocket } from 'test/fakeWebSocket';
import { act, renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import type { EditableAsset } from './ControlStepPanels';
import ShowPage from './ShowPage';

const project = { id: 7, name: 'Orbital Migration' };

const approval = (overrides = {}, maxRevisions = 2) =>
  buildStepRun({
    id: 401,
    stepId: 20,
    stepName: 'Sign off',
    stepPosition: 2,
    state: 'waiting_input',
    stepKind: 'approval',
    stepKindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail', allowEdit: true, maxRevisions },
    ...overrides,
  });

const revisedApproval = (id: number) =>
  approval({ id, state: 'completed', decision: 'revised', revisionInstruction: 'Shorter please' });

const draft: EditableAsset = { stepRunId: 401, id: 11, name: 'draft.md', content: 'Hello team' };

function renderReview(stepRuns = [approval()], editableAssets: EditableAsset[] = [], runOverrides = {}) {
  renderAuthedPage(<ShowPage />, {
    props: {
      project,
      run: buildWorkflowRun({ stepRuns, ...runOverrides }),
      assets: [],
      editableAssets,
      cableStream: 'signed-stream',
    },
  });
}

const panel = () => screen.getByRole('region', { name: 'Approval needed' });

describe('requesting another version from the approval panel', () => {
  beforeEach(() => {
    installFakeWebSocket();
  });

  it('offers the box when the step allows revisions and shows what is left', () => {
    renderReview();

    expect(within(panel()).getByRole('textbox', { name: 'What should change?' })).toBeInTheDocument();
    expect(within(panel()).getByRole('button', { name: 'Request another version' })).toBeInTheDocument();
    expect(within(panel()).getByText('2 of 2 revisions left')).toBeInTheDocument();
  });

  it('offers no box when the step allows no revisions', () => {
    renderReview([approval({}, 0)]);

    expect(screen.queryByRole('button', { name: 'Request another version' })).not.toBeInTheDocument();
  });

  it('offers no box to a viewer who cannot decide', () => {
    renderReview([approval()], [], { controllableByViewer: false });

    expect(screen.queryByRole('button', { name: 'Request another version' })).not.toBeInTheDocument();
  });

  it('requires an instruction before it posts', async () => {
    renderReview();

    expect(within(panel()).getByRole('button', { name: 'Request another version' })).toBeDisabled();
    await userEvent.type(within(panel()).getByRole('textbox', { name: 'What should change?' }), '   ');
    expect(within(panel()).getByRole('button', { name: 'Request another version' })).toBeDisabled();
  });

  it('posts the instruction to the revise route', async () => {
    renderReview();

    await userEvent.type(within(panel()).getByRole('textbox', { name: 'What should change?' }), 'Make it shorter');
    await userEvent.click(within(panel()).getByRole('button', { name: 'Request another version' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/revise_step',
      { step_run_id: 401, instruction: 'Make it shorter' },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('caps the instruction at 2,000 characters', () => {
    renderReview();

    expect(within(panel()).getByRole('textbox', { name: 'What should change?' })).toHaveAttribute('maxlength', '2000');
  });

  it('shows the refusal inline', async () => {
    renderReview();
    await userEvent.type(within(panel()).getByRole('textbox', { name: 'What should change?' }), 'Shorter');
    await userEvent.click(within(panel()).getByRole('button', { name: 'Request another version' }));

    const options = vi.mocked(router.post).mock.calls.at(-1)?.[2] as { onError: (e: Record<string, string>) => void };
    await act(async () => options.onError({ reviseStep: 'No revisions are left for this review.' }));

    expect(await within(panel()).findByRole('alert')).toHaveTextContent('No revisions are left for this review.');
  });

  it('counts earlier revisions of the step and names the current one', () => {
    renderReview([revisedApproval(301), approval({ id: 402 })]);

    expect(within(panel()).getByText('Revision 1 of 2')).toBeInTheDocument();
    expect(within(panel()).getByText('1 of 2 revisions left')).toBeInTheDocument();
  });

  it('drops the box once the limit is used up', () => {
    renderReview([revisedApproval(301), revisedApproval(302), approval({ id: 403 })]);

    expect(within(panel()).getByText('Revision 2 of 2')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Request another version' })).not.toBeInTheDocument();
    expect(within(panel()).getByRole('button', { name: 'Approve' })).toBeInTheDocument();
  });

  it('hides editing and the box while a revision is pending, and says it is waiting', () => {
    renderReview([approval({ decision: 'revised' })], [draft]);

    expect(within(panel()).getByText('Another version was requested, waiting for it.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Edit draft.md' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Request another version' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Approve' })).not.toBeInTheDocument();
  });

  it('labels a re-run as a revision and shows the feedback it was given', () => {
    renderReview([
      buildStepRun({
        id: 300,
        stepId: 10,
        stepName: 'Draft',
        stepPosition: 1,
        state: 'running',
        revisionOfStepRunId: 301,
        revisionInstruction: 'Shorter please',
      }),
    ]);

    expect(screen.getByText(/Session 1 · Revision/)).toBeInTheDocument();
  });
});
