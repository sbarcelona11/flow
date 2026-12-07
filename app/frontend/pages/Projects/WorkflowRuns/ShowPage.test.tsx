import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { buildRunnerBadge } from 'test/factories/runner';
import { buildSharedPermissions } from 'test/factories/sharedProps';
import { buildStep } from 'test/factories/step';
import { buildStepRun } from 'test/factories/stepRun';
import { buildSubStepRun } from 'test/factories/subStepRun';
import { buildWorkflowRun } from 'test/factories/workflowRun';
import { buildWorkflowRunAsset } from 'test/factories/workflowRunAsset';
import { FakeWebSocket, installFakeWebSocket } from 'test/fakeWebSocket';
import { answerFetch } from 'test/fetchStub';
import { inertiaState } from 'test/inertiaMock';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';
import type WorkflowRun from 'types/generated/WorkflowRun';

import ShowPage from './ShowPage';
import { formatWaitUntil } from './waitLabel';

const project = { id: 7, name: 'Orbital Migration' };

// Thin typed wrapper: buildWorkflowRun defaults to an empty stepRuns array, but every
// seed()-based test relies on the two-step default the old untyped makeRun provided, so
// re-seed it here (as typed StepRuns) and let callers override any WorkflowRun field.
function makeRun(overrides: Partial<WorkflowRun> = {}) {
  return buildWorkflowRun({
    stepRuns: [
      buildStepRun({ id: 101, stepId: 1, stepName: 'Compile Specs', stepPosition: 1, state: 'completed' }),
      buildStepRun({ id: 102, stepId: 2, stepName: 'Render Output', stepPosition: 2, state: 'pending' }),
    ],
    ...overrides,
  });
}

function seed(props: Record<string, unknown> = {}) {
  return {
    project,
    run: makeRun(),
    assets: [],
    cableStream: 'signed-stream',
    ...props,
  };
}

describe('Projects/WorkflowRuns/ShowPage', () => {
  beforeEach(() => {
    installFakeWebSocket();
  });

  it('holds a run on a suspended step and lets its owner restore it into the run', async () => {
    const fetchSpy = answerFetch({ 'POST /api/v1/terminal_sessions/:id/restore': { id: 902, projectId: 7 } });
    const expires = new Date(Date.now() + 5 * 24 * 60 * 60 * 1000 - 60_000).toISOString();
    const run = makeRun({
      state: 'running',
      stepRuns: [
        buildStepRun({
          id: 101,
          stepId: 1,
          stepName: 'Draft PRD',
          stepPosition: 1,
          state: 'suspended',
          terminalSessionId: 901,
          restorable: true,
          restoreExpiresAt: expires,
        }),
        buildStepRun({ id: 102, stepId: 2, stepName: 'Review PRD', stepPosition: 2, state: 'pending' }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText(/"Draft PRD" is suspended · 5 days left to restore/)).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Restore' }));

    await waitFor(() => expect(router.visit).toHaveBeenCalledWith(expect.stringContaining('/workflow_runs/')));
    fetchSpy.mockRestore();
  });

  it('links a restored step to the sessions it continues, oldest first', () => {
    const run = makeRun({
      stepRuns: [
        buildStepRun({
          id: 101,
          stepId: 1,
          stepName: 'Draft PRD',
          stepPosition: 1,
          state: 'completed',
          terminalSessionId: 905,
          sessionIds: [905, 903, 901],
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    const earlier = screen.getByText(/restored from/);
    expect(
      within(earlier)
        .getAllByRole('link')
        .map((link) => link.getAttribute('href')),
    ).toEqual(['/company/projects/7/sessions/901', '/company/projects/7/sessions/903']);
  });

  it('says where the run and each of its sessions runs, with the flag on', () => {
    const run = makeRun({ runnerId: 4, runner: buildRunnerBadge({ id: 4, name: 'Prod VPC' }) });
    renderAuthedPage(<ShowPage />, { props: { ...seed({ run }), features: { externalRunners: true } } });

    expect(screen.getByText('Runs on')).toBeInTheDocument();
    // The header and the two session cards.
    expect(screen.getAllByRole('link', { name: 'Prod VPC · Manual' })).toHaveLength(3);
  });

  it('says Hosted for a run without a runner, and nothing without the flag', () => {
    const { unmount } = renderAuthedPage(<ShowPage />, { props: { ...seed(), features: { externalRunners: true } } });
    expect(screen.getAllByText('Hosted')).toHaveLength(3);
    unmount();

    renderAuthedPage(<ShowPage />, { props: seed() });
    expect(screen.queryByText('Runs on')).not.toBeInTheDocument();
    expect(screen.queryByText('Hosted')).not.toBeInTheDocument();
  });

  it('names the workflow version each session ran, and warns when it changed mid-run', () => {
    const run = makeRun({
      workflowVersionNumbers: [7, 8],
      stepRuns: [
        buildStepRun({ id: 101, stepId: 1, stepName: 'Compile Specs', stepPosition: 1, workflowVersionNumber: 7 }),
        buildStepRun({ id: 102, stepId: 2, stepName: 'Render Output', stepPosition: 2, workflowVersionNumber: 8 }),
      ],
    });

    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('The workflow was saved while this run was in progress')).toBeInTheDocument();
    expect(screen.getByText('Session 1 · v7')).toBeInTheDocument();
    expect(screen.getByText('Session 2 · v8')).toBeInTheDocument();
    expect(screen.getByText('v7 → v8')).toBeInTheDocument();
  });

  it('says nothing about versions for a run that kept one', () => {
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ workflowVersionNumbers: [3] }) }) });

    expect(screen.queryByText('The workflow was saved while this run was in progress')).not.toBeInTheDocument();
    expect(screen.getByText('v3')).toBeInTheDocument();
  });

  it('renders the shared detail header: breadcrumb, name, status, id and stats', () => {
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ costCents: 1234 }) }) });

    expect(screen.getByRole('heading', { name: 'Nebula Pipeline' })).toBeInTheDocument();
    expect(screen.getByText('Run #42')).toBeInTheDocument();
    expect(screen.getByText('Running')).toBeInTheDocument();
    // Sessions, not "steps" — the run's units are sessions now, in the tab and
    // in the first stat card.
    expect(screen.getByRole('tab', { name: /^Sessions/ })).toBeInTheDocument();
    expect(screen.getByText('1/3')).toBeInTheDocument();
    expect(screen.getByText('$12.34')).toBeInTheDocument();
    // Runtime and user moved into the meta line the session detail also uses.
    expect(screen.getByText('Codex')).toBeInTheDocument();
    expect(screen.getByText('Dana Operator')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Sessions & Runs' })).toHaveAttribute(
      'href',
      '/company/projects/7/sessions',
    );
  });

  it('heads a run waiting for a session slot as Queued and treats it as still in flight', () => {
    const run = makeRun({
      state: 'queued',
      stepRuns: [
        buildStepRun({ id: 101, stepId: 1, stepName: 'Lint', stepPosition: 1, state: 'failed' }),
        buildStepRun({ id: 102, stepId: 2, stepName: 'Route', stepPosition: 2, state: 'pending' }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('Queued')).toBeInTheDocument();
    expect(screen.queryByText('Running')).not.toBeInTheDocument();
    // Retrying an earlier failure is offered once the run settles, not while it waits for a slot.
    expect(screen.queryByRole('button', { name: 'Retry session' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Cancel run' })).toBeInTheDocument();
  });

  it("names the team the run's owner was picked from", () => {
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ teamName: 'Planner' }) }) });

    expect(screen.getByText('Planner → Dana Operator')).toBeInTheDocument();
  });

  it('times the run from its first step leaving the queue', () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({
          state: 'completed',
          startedAt: '2026-06-23T10:00:00Z',
          executionStartedAt: '2026-06-23T10:10:00Z',
          completedAt: '2026-06-23T10:15:00Z',
        }),
      }),
    });

    expect(screen.getByText('5m 0s')).toBeInTheDocument();
  });

  it("times each session card from its session's start, not from when the step began waiting", () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({
          state: 'completed',
          executionStartedAt: '2026-06-23T10:10:00Z',
          completedAt: '2026-06-23T10:40:00Z',
          stepRuns: [
            buildStepRun({
              id: 101,
              stepName: 'Compile Specs',
              state: 'completed',
              startedAt: '2026-06-23T10:00:00Z',
              executionStartedAt: '2026-06-23T10:10:00Z',
              completedAt: '2026-06-23T10:17:00Z',
            }),
          ],
        }),
      }),
    });

    expect(screen.getByText('30m 0s')).toBeInTheDocument();
    expect(screen.getByText('7m 0s')).toBeInTheDocument();
    expect(screen.queryByText('17m 0s')).not.toBeInTheDocument();
  });

  it('links the board task the run was started for', () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({ run: makeRun({ task: { number: 12, title: 'Fix the login redirect' } }) }),
    });

    expect(screen.getByRole('link', { name: '#12 Fix the login redirect' })).toHaveAttribute(
      'href',
      '/company/projects/7/tasks/12',
    );
  });

  it('says which chat a chat-started run came from, linking back to the message', () => {
    const chatOrigin = {
      provider: 'Microsoft Teams',
      conversation: 'Sales / Onboarding',
      sender: 'Olo Brockhouse',
      url: 'https://teams.microsoft.com/l/message/19:abc/1',
    };
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ chatOrigin }) }) });

    expect(screen.getByRole('link', { name: 'Microsoft Teams · Sales / Onboarding · Olo Brockhouse' })).toHaveAttribute(
      'href',
      'https://teams.microsoft.com/l/message/19:abc/1',
    );
  });

  it("says when the run is a test run of a workflow draft, and numbers its versions as the draft's", () => {
    const run = makeRun({
      draftTest: true,
      workflowVersionNumbers: [2],
      stepRuns: [buildStepRun({ id: 101, stepId: 1, stepName: 'Say OK', stepPosition: 1, workflowVersionNumber: 2 })],
    });

    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('the draft — a test run')).toBeInTheDocument();
    expect(screen.getByText('Draft version')).toBeInTheDocument();
    expect(screen.getByText('draft v2')).toBeInTheDocument();
    expect(screen.getByText('Session 1 · draft v2')).toBeInTheDocument();
  });

  it('renders one session card per step run', () => {
    renderAuthedPage(<ShowPage />, { props: seed() });

    expect(screen.getByText('Session 1')).toBeInTheDocument();
    expect(screen.getByText('Session 2')).toBeInTheDocument();
    expect(screen.getByText('Compile Specs')).toBeInTheDocument();
    expect(screen.getByText('Render Output')).toBeInTheDocument();
  });

  it("links a session card to the step's terminal session", () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({
          stepRuns: [buildStepRun({ id: 401, stepName: 'Agent Step', stepPosition: 1, terminalSessionId: 88 })],
        }),
      }),
    });

    expect(screen.getByRole('link', { name: /open session/i })).toHaveAttribute(
      'href',
      '/company/projects/7/sessions/88',
    );
  });

  it('expands a session card to its prompt, steps and result note', async () => {
    const step = buildStepRun({
      id: 501,
      stepName: 'Generate',
      stepPosition: 1,
      state: 'completed',
      stepNote: 'Heads up: this step is flaky',
      initialPrompt: 'Generate the weekly deck',
      subStepRuns: [
        buildSubStepRun({ id: 1, state: 'completed', subStepName: 'Fetch data' }),
        buildSubStepRun({ id: 2, state: 'in_progress', subStepName: 'Transform' }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [step] }) }) });

    await userEvent.click(screen.getByRole('button', { name: /expand generate/i }));

    expect(screen.getByText('Generate the weekly deck')).toBeInTheDocument();
    // Inside a session the checklist items are Steps, and the counter is x/y.
    expect(screen.getByText('1/2')).toBeInTheDocument();
    expect(screen.getByText('Fetch data')).toBeInTheDocument();
    expect(screen.getByText('Heads up: this step is flaky')).toBeInTheDocument();
  });

  it('folds sessions skipped before they started into one row that lists why', async () => {
    const reason = 'All required outputs already exist from previous steps';
    const run = makeRun({
      state: 'completed',
      stepsCompleted: 2,
      stepsTotal: 4,
      stepRuns: [
        buildStepRun({ id: 1, stepName: 'Draft', stepPosition: 1, state: 'completed', terminalSessionId: 11 }),
        buildStepRun({ id: 2, stepName: 'Research', stepPosition: 2, state: 'skipped', skipReason: reason }),
        buildStepRun({ id: 3, stepName: 'Interview', stepPosition: 3, state: 'skipped', skipReason: reason }),
        buildStepRun({ id: 4, stepName: 'Publish', stepPosition: 4, state: 'completed', terminalSessionId: 14 }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('2/4 · 2 skipped')).toBeInTheDocument();
    expect(screen.getByText('Research, Interview')).toBeInTheDocument();
    expect(screen.getByText('2 skipped')).toBeInTheDocument();
    expect(screen.getByText('Session 4')).toBeInTheDocument();
    expect(screen.queryByText(reason)).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Expand skipped sessions 2–3' }));

    expect(screen.getByText('Session 2')).toBeInTheDocument();
    expect(screen.getByText('Session 3')).toBeInTheDocument();
    expect(screen.getAllByText(reason)).toHaveLength(2);
  });

  it('says which branch was not taken', async () => {
    const run = makeRun({
      state: 'completed',
      stepsCompleted: 2,
      stepsTotal: 3,
      stepRuns: [
        buildStepRun({
          id: 1,
          stepName: 'Check the totals',
          stepPosition: 1,
          stepKind: 'action',
          stepKindConfig: { target: 'condition' },
          state: 'completed',
          branchVerdict: 'then',
        }),
        buildStepRun({
          id: 2,
          stepName: 'Post to LinkedIn',
          stepPosition: 2,
          state: 'completed',
          terminalSessionId: 12,
        }),
        buildStepRun({
          id: 3,
          stepName: 'Post to X',
          stepPosition: 3,
          state: 'skipped',
          skipReason: 'Branch not taken (Check the totals)',
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('Took then')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Expand skipped session 3' }));
    expect(screen.getByText('Branch not taken (Check the totals)')).toBeInTheDocument();
  });

  it('links the child run', () => {
    const run = makeRun({
      state: 'running',
      stepRuns: [
        buildStepRun({
          id: 1,
          stepName: 'Build the client report',
          stepPosition: 1,
          stepKind: 'run_workflow',
          stepKindConfig: { workflowId: 7 },
          state: 'completed',
          childRuns: [{ id: 41, workflowName: 'Client report', state: 'completed' }],
        }),
        buildStepRun({
          id: 2,
          stepName: 'Build the second report',
          stepPosition: 2,
          stepKind: 'run_workflow',
          stepKindConfig: { workflowId: 8 },
          state: 'failed',
          errorMessage: 'Client report ended refused: This workflow has no steps.',
          childRuns: [],
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    const link = screen.getByRole('link', { name: 'Ran Client report' });
    expect(link).toHaveAttribute('href', '/company/projects/7/workflow_runs/41');
    expect(
      within(screen.getByRole('region', { name: 'Run a workflow: Build the client report' })).getByText('Completed'),
    ).toBeInTheDocument();
    const failed = screen.getByRole('region', { name: 'Run a workflow: Build the second report' });
    expect(within(failed).getByText('Client report ended refused: This workflow has no steps.')).toBeInTheDocument();
    expect(within(failed).queryByRole('link')).not.toBeInTheDocument();
  });

  it('says what a child run that has not finished is doing, not that it is running', () => {
    const run = makeRun({
      state: 'running',
      stepRuns: [
        buildStepRun({
          id: 1,
          stepName: 'Build the client report',
          stepPosition: 1,
          stepKind: 'run_workflow',
          stepKindConfig: { workflowId: 7 },
          state: 'running',
          childRuns: [
            { id: 41, workflowName: 'Client report', state: 'running' },
            { id: 42, workflowName: 'Second report', state: 'queued' },
            { id: 43, workflowName: 'Third report', state: 'pending' },
          ],
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByRole('link', { name: 'Running Client report' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Waiting for a slot: Second report' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Waiting to start: Third report' })).toBeInTheDocument();
  });

  it('shows the items of a For each and the approvals waiting, each linking to its run', () => {
    const run = makeRun({
      state: 'running',
      stepRuns: [
        buildStepRun({
          id: 1,
          stepName: 'Each client',
          stepPosition: 1,
          stepKind: 'run_workflow',
          stepKindConfig: { workflowId: 7, forEach: { items: { context: 'input.clients' } } },
          state: 'running',
          childRuns: [{ id: 41, workflowName: 'Client report', state: 'completed' }],
          loopSummary: {
            total: 3,
            completed: 1,
            failed: 0,
            running: 0,
            waiting: 1,
            notStarted: 1,
            cancelled: 0,
            items: [
              {
                index: 0,
                key: 'Acme',
                status: 'completed',
                runId: 41,
                runPath: '/company/projects/7/workflow_runs/41',
              },
              {
                index: 1,
                key: 'Globex',
                status: 'waiting',
                runId: 42,
                runPath: '/company/projects/7/workflow_runs/42',
              },
              { index: 2, key: 'Initech', status: 'not_started', runId: null, runPath: null },
            ],
          },
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    const panel = screen.getByRole('region', { name: 'Run a workflow: Each client' });
    expect(within(panel).getByRole('status')).toHaveTextContent('1 done · 1 waiting · 1 not started');
    expect(within(panel).getByText('1 of 3 approvals waiting')).toBeInTheDocument();
    expect(within(panel).getByRole('link', { name: 'Review item 2 (Globex)' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflow_runs/42',
    );
    expect(within(panel).getByRole('table', { name: 'Items' })).toBeInTheDocument();
    expect(within(panel).queryByRole('link', { name: 'Ran Client report' })).not.toBeInTheDocument();
  });

  it('reviews the approvals of a For each from the prop keyed by its step run, and posts the selection to the run', async () => {
    const run = makeRun({
      state: 'running',
      stepRuns: [
        buildStepRun({
          id: 1,
          stepName: 'Each client',
          stepPosition: 1,
          stepKind: 'run_workflow',
          stepKindConfig: { workflowId: 7, forEach: { items: { context: 'input.clients' } } },
          state: 'running',
          loopSummary: {
            total: 1,
            completed: 0,
            failed: 0,
            running: 0,
            waiting: 1,
            notStarted: 0,
            cancelled: 0,
            items: [
              { index: 0, key: 'Acme', status: 'waiting', runId: 41, runPath: '/company/projects/7/workflow_runs/41' },
            ],
          },
        }),
      ],
    });
    const approvalReviews = {
      1: [
        {
          index: 0,
          key: 'Acme',
          childRunId: 41,
          childRunPath: '/company/projects/7/workflow_runs/41',
          approvalStepRunId: 900,
          stepName: 'Sign off',
          canDecide: true,
          refusal: null,
          token: 'tok',
          preview: [{ name: 'draft.md', kind: 'text', excerpt: 'Hello Acme', imageUrl: null }],
        },
      ],
    };
    renderAuthedPage(<ShowPage />, { props: seed({ run, approvalReviews }) });

    const review = within(screen.getByRole('region', { name: 'Review approvals' }));
    expect(review.getByText('Hello Acme')).toBeInTheDocument();
    await userEvent.click(review.getByRole('button', { name: 'Approve 1 selected' }));

    expect(router.post).toHaveBeenCalledWith(
      expect.stringMatching(/\/workflow_runs\/\d+\/approve_items$/),
      { step_run_id: 1, items: [{ approval_step_run_id: 900, token: 'tok' }] },
      expect.anything(),
    );
  });

  it('shows the breadcrumb on a child run', () => {
    const run = makeRun({
      parent: {
        runId: 40,
        workflowName: 'Weekly digest',
        stepName: 'Build the client report',
        itemIndex: null,
        itemKey: null,
        itemsTotal: null,
      },
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    const nav = screen.getByRole('navigation', { name: 'Parent run' });
    expect(within(nav).getByRole('link', { name: 'Started by Weekly digest (run #40)' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflow_runs/40',
    );
  });

  it('has no breadcrumb on a top-level run', () => {
    renderAuthedPage(<ShowPage />, { props: seed() });

    expect(screen.queryByRole('navigation', { name: 'Parent run' })).not.toBeInTheDocument();
  });

  it('keeps a session skipped after it ran as a full card that says why', () => {
    const run = makeRun({
      state: 'completed',
      stepRuns: [
        buildStepRun({
          id: 1,
          stepName: 'Lint',
          stepPosition: 1,
          state: 'skipped',
          terminalSessionId: 21,
          skipReason: 'Skipped after failure (on_failure: skip)',
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByRole('link', { name: /open session/i })).toHaveAttribute(
      'href',
      '/company/projects/7/sessions/21',
    );
    expect(screen.getByText('Why it was skipped')).toBeInTheDocument();
    expect(screen.getByText('Skipped after failure (on_failure: skip)')).toBeInTheDocument();
  });

  it('fires a cancel request when Cancel run is clicked on an active run', async () => {
    renderAuthedPage(<ShowPage />, { props: seed() });

    await userEvent.click(screen.getByRole('button', { name: /cancel run/i }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/cancel',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  describe("someone else's run", () => {
    const notMine = (overrides: Partial<WorkflowRun> = {}) =>
      makeRun({ controllableByViewer: false, userName: 'Dana Operator', ...overrides });

    it('replaces Cancel with a line naming who started it', () => {
      renderAuthedPage(<ShowPage />, { props: seed({ run: notMine() }) });

      expect(screen.queryByRole('button', { name: /cancel run/i })).not.toBeInTheDocument();
      expect(screen.getAllByText(/Started by Dana Operator/).length).toBeGreaterThan(0);
    });

    it('drops the approve / skip / retry buttons on a waiting step', () => {
      const waiting = buildStepRun({
        id: 301,
        stepId: 3,
        stepName: 'Review Draft',
        stepPosition: 1,
        state: 'waiting_input',
      });

      renderAuthedPage(<ShowPage />, { props: seed({ run: notMine({ stepRuns: [waiting] }) }) });

      expect(screen.getByText(/"Review Draft" is waiting for your approval\./)).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /approve & continue/i })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /^skip$/i })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /^retry$/i })).not.toBeInTheDocument();
    });

    it('drops Retry session on a failed step', () => {
      const failed = buildStepRun({
        id: 302,
        stepId: 4,
        stepName: 'Render Output',
        stepPosition: 1,
        state: 'failed',
      });

      renderAuthedPage(<ShowPage />, {
        props: seed({ run: notMine({ state: 'failed', stepRuns: [failed] }) }),
      });

      expect(screen.queryByRole('button', { name: /retry session/i })).not.toBeInTheDocument();
      expect(screen.getAllByText(/Started by Dana Operator/).length).toBeGreaterThan(0);
    });
  });

  it('does not offer Cancel on a terminal run', () => {
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }) }) });

    expect(screen.queryByRole('button', { name: /cancel run/i })).not.toBeInTheDocument();
  });

  it('shows the empty state when the run has no sessions yet', () => {
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [] }) }) });

    expect(screen.getByText('This run has no sessions yet.')).toBeInTheDocument();
  });

  it('switches to the Assets tab and shows the empty message', async () => {
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }), assets: [] }) });

    await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

    expect(screen.getByText(/No assets yet/)).toBeInTheDocument();
  });

  it('shows the quota banner and re-runs the workflow on a failed quota run', async () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({ state: 'failed', failureReason: 'quota_exceeded', failedAccountName: 'Acme Cloud' }),
      }),
    });

    const banner =
      screen.getByText('Workflow stopped: account ran out of credits').closest('[role="alert"]') ?? document.body;
    expect(within(banner as HTMLElement).getByText('Acme Cloud')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: /re-run workflow/i }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs',
      expect.objectContaining({
        workflowRun: expect.objectContaining({ workflowId: 9, mode: 'interactive' }),
      }),
      expect.any(Object),
    );
  });

  it('says a paused run is waiting for a login and links to signing in again', () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({
          state: 'paused',
          authPause: { agentType: 'claude_code', since: '2026-10-08T10:00:00Z' },
        }),
      }),
    });

    expect(screen.getByRole('alert', { name: /Paused: the Claude Code login needs renewing/ })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Sign in again' })).toHaveAttribute(
      'href',
      '/profile?authenticate=claude_code',
    );
  });

  it('shows no login banner on a run that is not waiting for one', () => {
    renderAuthedPage(<ShowPage />, { props: seed() });

    expect(screen.queryByText(/login needs renewing/)).not.toBeInTheDocument();
  });

  it('names where a failed run stopped instead of when it started', () => {
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({
          state: 'failed',
          stepRuns: [buildStepRun({ id: 601, stepName: 'Post to Slack', stepPosition: 2, state: 'failed' })],
        }),
      }),
    });

    expect(screen.getByText('Failed at')).toBeInTheDocument();
    expect(screen.getAllByText('Post to Slack').length).toBeGreaterThan(0);
  });

  it('approves a session waiting for input', async () => {
    const waiting = buildStepRun({ id: 201, stepName: 'Review Plan', stepPosition: 1, state: 'waiting_input' });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [waiting] }) }) });

    expect(screen.getByText(/is waiting for your approval/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: /approve & continue/i }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/approve_step',
      { step_run_id: 201 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  describe('control steps', () => {
    const NOW = new Date('2026-11-18T09:00:00Z');

    beforeEach(() => {
      vi.useFakeTimers({ toFake: ['Date'] });
      vi.setSystemTime(NOW);
    });

    afterEach(() => {
      vi.useRealTimers();
    });

    const approval = (overrides = {}) =>
      buildStepRun({
        id: 401,
        stepName: 'Sign off',
        stepPosition: 1,
        state: 'waiting_input',
        stepKind: 'approval',
        stepKindConfig: { timeoutSeconds: 86_400, onTimeout: 'fail' },
        stepInstructions: 'Check the migration plan before it runs.',
        startedAt: new Date(NOW.getTime() - 60 * 60 * 1000).toISOString(),
        ...overrides,
      });

    it('shows Approve and Reject with a note field for an approval step waiting for a decision', () => {
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [approval()] }) }) });

      expect(screen.getByText('Approval needed')).toBeInTheDocument();
      expect(screen.getByText('Check the migration plan before it runs.')).toBeInTheDocument();
      expect(screen.getByText('Expires in 23 h')).toBeInTheDocument();
      expect(screen.getByLabelText('Note (optional)')).toHaveAttribute('id', 'approval-note');
      expect(screen.getByRole('button', { name: 'Approve' })).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Reject' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: /approve & continue/i })).not.toBeInTheDocument();
    });

    it('tells a viewer who cannot decide an approval whose run it is', () => {
      renderAuthedPage(<ShowPage />, {
        props: seed({
          run: makeRun({
            controllableByViewer: false,
            userName: 'Dana Operator',
            stepRuns: [approval({ canDecide: false })],
          }),
        }),
      });

      const panel = screen.getByRole('region', { name: 'Approval needed' });
      expect(
        within(panel).getByText('Started by Dana Operator — only they or a company admin can control this run.'),
      ).toBeInTheDocument();
      expect(within(panel).queryByRole('button', { name: 'Approve' })).not.toBeInTheDocument();
    });

    it('shows who is awaited and no buttons to a starter who is not listed', () => {
      renderAuthedPage(<ShowPage />, {
        props: seed({
          run: makeRun({
            controllableByViewer: true,
            stepRuns: [approval({ canDecide: false, awaitedReviewers: ['Ana'] })],
          }),
        }),
      });

      const panel = screen.getByRole('region', { name: 'Approval needed' });
      expect(within(panel).getByText('Waiting for Ana (or a company admin)')).toBeInTheDocument();
      expect(within(panel).queryByRole('button', { name: 'Approve' })).not.toBeInTheDocument();
    });

    it('says a company admin decides when no listed reviewer can', () => {
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ stepRuns: [approval({ canDecide: false, awaitedReviewers: [] })] }) }),
      });

      expect(screen.getByText('Waiting for a company admin')).toBeInTheDocument();
    });

    it('a listed reviewer who did not start the run gets the buttons', () => {
      renderAuthedPage(<ShowPage />, {
        props: seed({
          run: makeRun({
            controllableByViewer: false,
            userName: 'Dana Operator',
            stepRuns: [approval({ canDecide: true, awaitedReviewers: ['Ana'] })],
          }),
        }),
      });

      const panel = screen.getByRole('region', { name: 'Approval needed' });
      expect(within(panel).getByRole('button', { name: 'Approve' })).toBeInTheDocument();
      expect(within(panel).getByRole('button', { name: 'Reject' })).toBeInTheDocument();
    });

    it('posts the note to reject_step when Reject is clicked', async () => {
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [approval()] }) }) });

      await userEvent.type(screen.getByLabelText('Note (optional)'), 'Wrong client');
      await userEvent.click(screen.getByRole('button', { name: 'Reject' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/workflow_runs/42/reject_step',
        { step_run_id: 401, note: 'Wrong client' },
        expect.objectContaining({ preserveScroll: true }),
      );
    });

    it('keeps Approve & continue for an agent step waiting for input', () => {
      const waiting = buildStepRun({ id: 402, stepName: 'Review Plan', stepPosition: 1, state: 'waiting_input' });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [waiting] }) }) });

      expect(screen.getByRole('button', { name: /approve & continue/i })).toBeInTheDocument();
      expect(screen.queryByText('Approval needed')).not.toBeInTheDocument();
    });

    it('shows who approved once an approval is resolved', () => {
      const resolved = approval({ state: 'completed', stepNote: 'Approved by Dana Operator: ship it' });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [resolved] }) }) });

      expect(screen.getAllByText('Approved by Dana Operator: ship it').length).toBeGreaterThan(0);
      expect(screen.queryByRole('button', { name: 'Reject' })).not.toBeInTheDocument();
    });

    const runningWait = (overrides = {}) =>
      buildStepRun({
        id: 404,
        stepName: 'Cool off',
        stepPosition: 1,
        state: 'running',
        stepKind: 'wait',
        stepKindConfig: { delaySeconds: 3600 },
        startedAt: NOW.toISOString(),
        waitUntil: '2026-11-18T10:00:00Z',
        ...overrides,
      });

    it('shows when a delayed wait step will continue', () => {
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [runningWait()] }) }) });

      expect(screen.getByText(`Waiting until ${formatWaitUntil('2026-11-18T10:00:00Z')}`)).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Approve' })).not.toBeInTheDocument();
    });

    it('shows the time a context-key wait resolved to, not the key', () => {
      const wait = runningWait({
        stepKindConfig: { untilContextKey: 'campaign.publish_at' },
        waitUntil: '2026-11-19T15:30:00Z',
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [wait] }) }) });

      expect(screen.getByText(`Waiting until ${formatWaitUntil('2026-11-19T15:30:00Z')}`)).toBeInTheDocument();
      expect(screen.queryByText(/campaign\.publish_at/)).not.toBeInTheDocument();
    });

    it('skips a running wait step through a Skip wait modal', async () => {
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [runningWait()] }) }) });

      await userEvent.click(screen.getByRole('button', { name: /^Skip$/ }));
      expect(await screen.findByRole('dialog', { name: 'Skip wait' })).toBeInTheDocument();
      await userEvent.type(screen.getByLabelText('Reason (optional)'), 'Ship now');
      await userEvent.click(screen.getByRole('button', { name: 'Skip wait' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/workflow_runs/42/skip_step',
        { reason: 'Ship now', step_run_id: 404 },
        expect.objectContaining({ preserveScroll: true }),
      );
      await new Promise((resolve) => setTimeout(resolve, 250));
    });

    it("offers no Skip on someone else's running wait step", () => {
      renderAuthedPage(<ShowPage />, {
        props: seed({
          run: makeRun({ controllableByViewer: false, userName: 'Dana Operator', stepRuns: [runningWait()] }),
        }),
      });

      expect(screen.queryByRole('button', { name: /^Skip$/ })).not.toBeInTheDocument();
    });
  });

  it('retries a session waiting for input', async () => {
    const waiting = buildStepRun({ id: 202, stepName: 'Review Plan', stepPosition: 1, state: 'waiting_input' });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [waiting] }) }) });

    await userEvent.click(screen.getByRole('button', { name: /^Retry$/ }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/retry_step',
      { step_run_id: 202 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('retries a step of a running run in place without asking about actions other steps sent', async () => {
    const waiting = buildStepRun({ id: 204, stepName: 'Review Plan', stepPosition: 1, state: 'waiting_input' });
    const run = makeRun({
      stepRuns: [waiting],
      resendableActions: [
        {
          stepRunId: 301,
          stepId: 31,
          stepName: 'Invoice',
          targetLabel: 'Billing · create_invoice',
          effect: 'write',
          outcome: 'succeeded',
        },
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    await userEvent.click(screen.getByRole('button', { name: /^Retry$/ }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/retry_step',
      { step_run_id: 204 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it("lists only the retried step's own actions when retrying a running run in place", async () => {
    const waiting = buildStepRun({ id: 205, stepName: 'Review Plan', stepPosition: 1, state: 'waiting_input' });
    const run = makeRun({
      stepRuns: [waiting],
      resendableActions: [
        {
          stepRunId: 301,
          stepId: 31,
          stepName: 'Invoice',
          targetLabel: 'Billing · create_invoice',
          effect: 'write',
          outcome: 'succeeded',
        },
        {
          stepRunId: 205,
          stepId: 1,
          stepName: 'Review Plan',
          targetLabel: 'Mail · send',
          effect: 'send',
          outcome: 'unknown',
        },
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    await userEvent.click(screen.getByRole('button', { name: /^Retry$/ }));

    expect(await screen.findByText(/Review Plan — Mail · send \(send, outcome unknown\)/)).toBeInTheDocument();
    expect(screen.queryByText(/Billing · create_invoice/)).not.toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();
  });

  it('lists the actions of earlier attempts of the step when retrying a running run in place', async () => {
    const second = buildStepRun({ id: 207, stepId: 4, stepName: 'Notify', stepPosition: 1, state: 'waiting_input' });
    const run = makeRun({
      stepRuns: [second],
      resendableActions: [
        {
          stepRunId: 206,
          stepId: 4,
          stepName: 'Notify',
          targetLabel: 'Mail · send',
          effect: 'send',
          outcome: 'unknown',
        },
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    await userEvent.click(screen.getByRole('button', { name: /^Retry$/ }));

    expect(await screen.findByText(/Notify — Mail · send \(send, outcome unknown\)/)).toBeInTheDocument();
    expect(router.post).not.toHaveBeenCalled();
  });

  it('shows an action whose call never finished as not finished', async () => {
    const waiting = buildStepRun({ id: 208, stepId: 5, stepName: 'Notify', stepPosition: 1, state: 'waiting_input' });
    const run = makeRun({
      stepRuns: [waiting],
      resendableActions: [
        { stepRunId: 208, stepId: 5, stepName: 'Notify', targetLabel: 'Mail · send', effect: 'send', outcome: null },
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    await userEvent.click(screen.getByRole('button', { name: /^Retry$/ }));

    expect(await screen.findByText(/Notify — Mail · send \(send, not finished\)/)).toBeInTheDocument();
  });

  it('opens the skip modal and posts skip_step with a typed reason', async () => {
    const waiting = buildStepRun({ id: 203, stepName: 'Review Plan', stepPosition: 1, state: 'waiting_input' });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [waiting] }) }) });

    await userEvent.click(screen.getByRole('button', { name: /^Skip$/ }));

    expect(await screen.findByRole('dialog', { name: 'Skip session' })).toBeInTheDocument();
    const reason = await screen.findByLabelText('Reason (optional)');
    await userEvent.type(reason, 'Not needed for this run');

    await userEvent.click(screen.getByRole('button', { name: 'Skip session' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/skip_step',
      { reason: 'Not needed for this run', step_run_id: 203 },
      expect.objectContaining({ preserveScroll: true }),
    );

    // Let the modal's open-transition lifecycle timer drain while still mounted,
    // so it doesn't setState on the unmounted tree after RTL cleanup (Mantine
    // Transition schedules a ~200ms timer even under env="test").
    await new Promise((resolve) => setTimeout(resolve, 250));
  });

  it('retries a failed session from the action bar and shows its error in the card', async () => {
    const failed = buildStepRun({
      id: 204,
      stepName: 'Deploy',
      stepPosition: 1,
      state: 'failed',
      errorMessage: 'Connection refused by registry',
    });
    renderAuthedPage(<ShowPage />, {
      props: seed({ run: makeRun({ state: 'failed', stepRuns: [failed] }) }),
    });

    // A failed session card opens expanded, so the error is visible without a click.
    expect(screen.getByText('Connection refused by registry')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: /retry session/i }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/retry_step',
      { step_run_id: 204 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  describe('action steps', () => {
    const call = {
      targetType: 'mcp_tool',
      serverName: 'Billing',
      toolName: 'create_invoice',
      effect: 'write',
      outcome: 'succeeded',
      durationMs: 1500,
      error: null,
    };

    it('shows the tool, effect and output of a finished action', () => {
      const action = buildStepRun({
        id: 301,
        stepName: 'Invoice',
        stepKind: 'action',
        state: 'completed',
        actionCall: call,
      });
      const output = buildWorkflowRunAsset({
        id: 5,
        name: 'result.json',
        producedByStepRunId: 301,
        downloadUrl: '/files/result.json',
      });
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ state: 'completed', stepRuns: [action] }), assets: [output] }),
      });

      expect(screen.getByText('Calls Billing · create_invoice')).toBeInTheDocument();
      expect(screen.getByText('write')).toBeInTheDocument();
      expect(screen.getByText('Succeeded · 1.5 s')).toBeInTheDocument();
      expect(screen.getByRole('link', { name: 'result.json' })).toHaveAttribute('href', '/files/result.json');
    });

    it('the run page shows the method and path an action called', () => {
      const action = buildStepRun({
        id: 302,
        stepName: 'Bill',
        stepKind: 'action',
        state: 'completed',
        actionCall: {
          ...call,
          targetType: 'rest_operation',
          serverName: 'Billing API',
          toolName: 'POST /invoices',
        },
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed', stepRuns: [action] }) }) });

      expect(screen.getByText('Calls Billing API · POST /invoices')).toBeInTheDocument();
    });

    it('says the operation is gone when a REST target went missing', () => {
      const action = buildStepRun({
        id: 303,
        stepName: 'Bill',
        stepKind: 'action',
        state: 'failed',
        errorCategory: 'action_target_missing',
        actionCall: {
          ...call,
          targetType: 'rest_operation',
          serverName: 'Billing API',
          toolName: 'POST /invoices',
          outcome: 'failed',
        },
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'failed', stepRuns: [action] }) }) });

      expect(screen.getByText('The operation is no longer available in this project')).toBeInTheDocument();
    });

    it('explains an outcome-unknown failure', () => {
      const action = buildStepRun({
        id: 302,
        stepName: 'Invoice',
        stepKind: 'action',
        state: 'failed',
        errorCategory: 'action_outcome_unknown',
        errorMessage: 'This action may already have run.',
        actionCall: {
          ...call,
          outcome: 'unknown',
          error: 'This action may already have run, so it was not sent again.',
        },
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'failed', stepRuns: [action] }) }) });

      expect(screen.getByText('May already have run — not sent again')).toBeInTheDocument();
      expect(screen.getByText('This action may already have run, so it was not sent again.')).toBeInTheDocument();
    });

    it('an action step waiting on its provider shows "Waiting for … to finish" and its give-up time', () => {
      const deadlineAt = '2026-11-24T14:20:00Z';
      const action = buildStepRun({
        id: 305,
        stepName: 'Make image',
        stepKind: 'action',
        state: 'running',
        actionCall: { ...call, outcome: null, durationMs: null },
        actionJob: { state: 'processing', deadlineAt, polls: 3, queued: false },
      });
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ state: 'running', stepRuns: [action] }) }),
      });

      const giveUpAt = new Date(deadlineAt).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
      expect(
        screen.getByText(`Waiting for Billing to finish · checked 3 times · gives up at ${giveUpAt}`),
      ).toBeInTheDocument();
    });

    it('a queued action says it waits for a free slot and has not been sent', () => {
      const deadlineAt = '2026-11-24T14:20:00Z';
      const action = buildStepRun({
        id: 307,
        stepName: 'Make image',
        stepKind: 'action',
        state: 'running',
        actionCall: null,
        actionJob: { state: 'queued', deadlineAt, polls: 0, queued: true },
      });
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ state: 'running', stepRuns: [action] }) }),
      });

      const giveUpAt = new Date(deadlineAt).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
      expect(
        screen.getByText(
          `Waiting for a free slot at the provider, so it has not been sent yet · gives up at ${giveUpAt}`,
        ),
      ).toBeInTheDocument();
    });

    it('action_timed_out shows "Did not finish in time"', () => {
      const action = buildStepRun({
        id: 306,
        stepName: 'Make image',
        stepKind: 'action',
        state: 'failed',
        errorCategory: 'action_timed_out',
        errorMessage: 'Billing did not finish within 15 minutes.',
        actionCall: { ...call, outcome: 'failed', error: 'Billing did not finish within 15 minutes.' },
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'failed', stepRuns: [action] }) }) });

      expect(screen.getByText('Did not finish in time')).toBeInTheDocument();
    });

    it('names the server that needs connecting', () => {
      const action = buildStepRun({
        id: 303,
        stepKind: 'action',
        state: 'failed',
        errorCategory: 'action_auth_required',
        actionCall: { ...call, outcome: 'failed' },
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'failed', stepRuns: [action] }) }) });

      expect(screen.getByText('Needs Billing to be connected')).toBeInTheDocument();
    });

    it('offers Skip action on a running action to the run owner', async () => {
      const action = buildStepRun({
        id: 304,
        stepName: 'Ship parcel',
        stepKind: 'action',
        state: 'running',
        actionCall: {
          ...call,
          targetType: 'wrapper',
          serverName: null,
          toolName: 'Ship Parcel',
          outcome: null,
          durationMs: null,
        },
      });
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ state: 'running', stepRuns: [action] }) }),
      });

      expect(screen.getByText('Runs Ship Parcel')).toBeInTheDocument();
      expect(screen.getAllByText('Running…').length).toBeGreaterThan(0);

      await userEvent.click(screen.getByRole('button', { name: 'Skip' }));
      expect(
        await screen.findByText(
          'Skipping stops waiting for this action. A call or Wrapper it already started may still complete.',
        ),
      ).toBeInTheDocument();
      await userEvent.click(await screen.findByRole('button', { name: 'Skip action' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/workflow_runs/42/skip_step',
        { reason: null, step_run_id: 304 },
        expect.objectContaining({ preserveScroll: true }),
      );
      await new Promise((resolve) => setTimeout(resolve, 250));
    });

    it('does not offer Skip to someone who does not control the run', () => {
      const action = buildStepRun({ id: 305, stepKind: 'action', state: 'running', actionCall: null });
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ state: 'running', controllableByViewer: false, stepRuns: [action] }) }),
      });

      expect(screen.queryByRole('button', { name: 'Skip' })).not.toBeInTheDocument();
    });

    it('asks before retrying a run that already sent an action, then confirms the resend', async () => {
      const failed = buildStepRun({ id: 306, stepName: 'Deploy', state: 'failed', errorMessage: 'boom' });
      const run = makeRun({
        state: 'failed',
        stepRuns: [failed],
        resendableActions: [
          {
            stepRunId: 301,
            stepId: 31,
            stepName: 'Invoice',
            targetLabel: 'Billing · create_invoice',
            effect: 'write',
            outcome: 'unknown',
          },
        ],
      });
      renderAuthedPage(<ShowPage />, { props: seed({ run }) });

      await userEvent.click(screen.getByRole('button', { name: /retry session/i }));

      expect(router.post).not.toHaveBeenCalled();
      expect(
        await screen.findByText(/Invoice — Billing · create_invoice \(write, outcome unknown\)/),
      ).toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: 'Retry and send again' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/workflow_runs/42/retry_step',
        { step_run_id: 306, confirm_resend: true },
        expect.objectContaining({ preserveScroll: true }),
      );
      await new Promise((resolve) => setTimeout(resolve, 250));
    });
  });

  it('shows the live console beside the session list while a session is running', async () => {
    const running = buildStepRun({
      id: 701,
      stepName: 'Collect data',
      stepPosition: 1,
      state: 'running',
      websocketUrl: 'wss://host.test/t/abc/tty/ws',
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [running] }) }) });

    expect(screen.getByText('Live')).toBeInTheDocument();
    expect(screen.getByText('Session 1 · Collect data')).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Terminal' })).toBeInTheDocument();
    await waitFor(() => expect(FakeWebSocket.latest()?.url).toBe('wss://host.test/t/abc/tty/ws'));
  });

  it('says the live view is private, instead of starting forever, when the owner does not share it', () => {
    const running = buildStepRun({ id: 703, stepName: 'Collect data', state: 'running', liveViewPrivate: true });
    renderAuthedPage(<ShowPage />, {
      props: seed({ run: makeRun({ userName: 'gamma.flow@aixle.com', stepRuns: [running] }) }),
    });

    expect(screen.getByText('Live view is private')).toBeInTheDocument();
    expect(screen.getByText(/gamma\.flow@aixle\.com doesn.t show running sessions/)).toBeInTheDocument();
    expect(screen.queryByText('Session starting…')).not.toBeInTheDocument();
    expect(FakeWebSocket.latest()).toBeUndefined();
  });

  it('says a step is starting while its terminal is not up yet', () => {
    const running = buildStepRun({ id: 704, stepName: 'Collect data', state: 'running' });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [running] }) }) });

    expect(screen.getByText('Session starting…')).toBeInTheDocument();
    expect(screen.queryByText('Live view is private')).not.toBeInTheDocument();
  });

  it.each(['finishing', 'finished'])(
    'says a step is finishing, not starting, while its %s session winds down',
    (terminalSessionState) => {
      const running = buildStepRun({ id: 705, stepName: 'Collect data', state: 'running', terminalSessionState });
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [running] }) }) });

      expect(screen.getByText('Session finishing…')).toBeInTheDocument();
      expect(screen.queryByText('Session starting…')).not.toBeInTheDocument();
    },
  );

  it('shows a console and action bar for every concurrently active step in a parallel run', async () => {
    const runningA = buildStepRun({
      id: 711,
      stepName: 'Collect data',
      stepPosition: 1,
      state: 'running',
      websocketUrl: 'wss://host.test/t/a/tty/ws',
      terminalSessionId: 91,
      allowNonInteractive: false,
    });
    const waitingB = buildStepRun({
      id: 712,
      stepName: 'Review draft',
      stepPosition: 2,
      state: 'waiting_input',
      websocketUrl: 'wss://host.test/t/b/tty/ws',
    });
    renderAuthedPage(<ShowPage />, {
      props: seed({ run: makeRun({ mode: 'interactive', stepRuns: [runningA, waitingB] }) }),
    });

    // Both steps get their own console.
    expect(screen.getAllByRole('group', { name: 'Terminal' })).toHaveLength(2);
    await waitFor(() =>
      expect(FakeWebSocket.instances.map((socket) => socket.url).sort()).toEqual([
        'wss://host.test/t/a/tty/ws',
        'wss://host.test/t/b/tty/ws',
      ]),
    );

    // Both steps get their own action bar — the running one can be finished,
    // the waiting one can be approved, and each targets its own step_run_id.
    expect(screen.getByText(/"Collect data" is running interactively/)).toBeInTheDocument();
    expect(screen.getByText(/"Review draft" is waiting for your approval/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: /approve & continue/i }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/workflow_runs/42/approve_step',
      { step_run_id: 712 },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('hides the console on the Assets tab', async () => {
    const running = buildStepRun({
      id: 702,
      stepName: 'Collect data',
      stepPosition: 1,
      state: 'running',
      websocketUrl: 'wss://host.test/t/abc/tty/ws',
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ stepRuns: [running] }) }) });

    await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

    expect(screen.queryByRole('group', { name: 'Terminal' })).not.toBeInTheDocument();
  });

  it('lists assets with download and promote controls', async () => {
    const assets = [
      buildWorkflowRunAsset({
        id: 11,
        name: 'report.pdf',
        contentType: 'application/pdf',
        fileSize: 2048,
        stepName: 'Compile Specs',
        downloadUrl: 'https://files.example.com/report.pdf',
      }),
    ];
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }), assets }) });

    await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

    expect(screen.getByText('report.pdf')).toBeInTheDocument();
    expect(screen.getByText('1 file')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Download/ })).toHaveAttribute(
      'href',
      'https://files.example.com/report.pdf',
    );
    expect(screen.getByRole('button', { name: /promote all to project/i })).toBeInTheDocument();
  });

  describe('AI-generated files', () => {
    const provenance = { generatedBy: 'Gemini / generate_image', model: 'gemini-2.5-flash-image', aiGenerated: true };

    it('marks an AI-generated file on the Assets tab with a bounded preview, and not its plain neighbour', async () => {
      const assets = [
        buildWorkflowRunAsset({
          id: 11,
          name: 'image.png',
          contentType: 'image/png',
          downloadUrl: '/files/image.png',
          provenance,
        }),
        buildWorkflowRunAsset({ id: 12, name: 'notes.pdf' }),
      ];
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }), assets }) });

      await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

      expect(screen.getAllByText('AI-generated')).toHaveLength(1);
      expect(screen.getAllByRole('img')).toHaveLength(1);
      expect(screen.getByRole('img', { name: 'image.png' })).toHaveAttribute('loading', 'lazy');
      await userEvent.hover(screen.getByText('AI-generated'));
      expect(await screen.findByRole('tooltip')).toHaveTextContent(
        'Made by Gemini / generate_image with gemini-2.5-flash-image',
      );
    });

    it('marks the step output of an action step', () => {
      const action = buildStepRun({
        id: 401,
        stepName: 'Draw',
        stepKind: 'action',
        state: 'completed',
        actionCall: null,
      });
      const output = buildWorkflowRunAsset({
        id: 6,
        name: 'image.png',
        contentType: 'image/png',
        producedByStepRunId: 401,
        downloadUrl: '/files/image.png',
        provenance,
      });
      renderAuthedPage(<ShowPage />, {
        props: seed({ run: makeRun({ state: 'completed', stepRuns: [action] }), assets: [output] }),
      });

      expect(screen.getAllByText('AI-generated')).toHaveLength(1);
      expect(screen.getByRole('link', { name: 'image.png' })).toBeInTheDocument();
      expect(screen.getByRole('img', { name: 'image.png' })).toHaveAttribute('src', '/files/image.png');
    });

    it('shows no badge for a file a person or a tool made', async () => {
      const assets = [buildWorkflowRunAsset({ id: 13, provenance: { ...provenance, aiGenerated: false } })];
      renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }), assets }) });

      await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

      expect(screen.queryByText('AI-generated')).not.toBeInTheDocument();
    });
  });

  it('links a shared output to its public page and stops sharing it', async () => {
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockResolvedValue(new Response('{}', { status: 200, headers: { 'Content-Type': 'application/json' } }));
    const assets = [buildWorkflowRunAsset({ id: 33, name: 'summary.md', shareUrl: 'https://flow.test/share/abc' })];
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }), assets }) });

    await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

    expect(screen.getByRole('link', { name: /Public link/ })).toHaveAttribute('href', 'https://flow.test/share/abc');
    await userEvent.click(screen.getByRole('button', { name: /Stop sharing/ }));

    await waitFor(() => {
      expect(fetchSpy).toHaveBeenCalledWith(
        '/api/v1/projects/7/workflow_runs/42/workflow_run_assets/33/share',
        expect.objectContaining({ method: 'DELETE' }),
      );
    });
    fetchSpy.mockRestore();
  });

  it('shows a viewer the public link but not the control to stop sharing', async () => {
    const assets = [buildWorkflowRunAsset({ id: 33, name: 'summary.md', shareUrl: 'https://flow.test/share/abc' })];
    renderAuthedPage(<ShowPage />, {
      props: seed({
        run: makeRun({ state: 'completed' }),
        assets,
        permissions: buildSharedPermissions({ isAdmin: false, canWrite: false }),
      }),
    });

    await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));

    expect(screen.getByRole('link', { name: /Public link/ })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Stop sharing/ })).not.toBeInTheDocument();
  });

  it('promotes a single asset through the promote modal via apiFetch', async () => {
    const fetchSpy = vi
      .spyOn(globalThis, 'fetch')
      .mockResolvedValue(new Response('{}', { status: 200, headers: { 'Content-Type': 'application/json' } }));

    const assets = [
      buildWorkflowRunAsset({ id: 22, name: 'artifact.zip', contentType: 'application/zip', fileSize: null }),
    ];
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'completed' }), assets }) });

    await userEvent.click(screen.getByRole('tab', { name: /^Assets/ }));
    await userEvent.click(screen.getByRole('button', { name: /^Promote$/ }));

    expect(await screen.findByText('Promote "artifact.zip"')).toBeInTheDocument();

    const folder = screen.getByLabelText('Folder (optional)');
    await userEvent.type(folder, 'reports');
    // Two buttons read "Promote" once the modal is open — confirm inside it.
    const dialog = screen.getByRole('dialog');
    await userEvent.click(within(dialog).getByRole('button', { name: /^Promote$/ }));

    await waitFor(() => {
      expect(fetchSpy).toHaveBeenCalledWith(
        '/api/v1/projects/7/workflow_runs/42/workflow_run_assets/22/export',
        expect.objectContaining({ method: 'POST', body: JSON.stringify({ folder: 'reports' }) }),
      );
    });

    fetchSpy.mockRestore();
    await new Promise((resolve) => setTimeout(resolve, 250));
  });
});

describe('Projects/WorkflowRuns/ShowPage budget caps', () => {
  beforeEach(() => {
    installFakeWebSocket();
  });

  const stopMessage = 'Budget exceeded: this step spent $1.02 of its $1.00 cap.';

  it('shows live spend against the cap on a capped agent step, and nothing on an uncapped one', () => {
    const run = makeRun({
      stepRuns: [
        buildStepRun({ id: 101, stepName: 'Compile Specs', state: 'running', budgetCents: 100, budgetSpentCents: 42 }),
        buildStepRun({ id: 102, stepName: 'Render Output', stepPosition: 2, state: 'pending' }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getAllByText('Spent $0.42 of $1.00')).toHaveLength(1);
    expect(screen.queryByText(/Stopped at its budget cap/)).not.toBeInTheDocument();
  });

  it('says a failed agent step stopped at its cap, with its message', () => {
    const run = makeRun({
      state: 'failed',
      stepRuns: [
        buildStepRun({
          id: 101,
          state: 'failed',
          errorCategory: 'budget_exceeded',
          errorMessage: stopMessage,
          budgetCents: 100,
          budgetSpentCents: 102,
          budgetStop: { scope: 'step', capCents: 100, spentCents: 102 },
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('Stopped at its budget cap')).toBeInTheDocument();
    expect(screen.getByText('Spent $1.02 of $1.00')).toBeInTheDocument();
    expect(screen.getByText(stopMessage)).toBeInTheDocument();
  });

  it('explains a budget failure on an action step and shows its spend', () => {
    const action = buildStepRun({
      id: 301,
      stepName: 'Render',
      stepKind: 'action',
      state: 'failed',
      errorCategory: 'budget_exceeded',
      errorMessage:
        'Budget exceeded: this call is estimated at $0.40 and the step has $0.25 left of its $1.00 cap, so it was not sent.',
      budgetCents: 100,
      budgetSpentCents: 75,
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run: makeRun({ state: 'failed', stepRuns: [action] }) }) });

    expect(screen.getByText('Stopped at its budget cap')).toBeInTheDocument();
    expect(screen.getByText('Spent $0.75 of $1.00')).toBeInTheDocument();
    expect(screen.getByText(/so it was not sent/)).toBeInTheDocument();
  });

  it('alerts on a failed run that hit its cap, with spend, advice and what Retry does', () => {
    const run = makeRun({ state: 'failed', failureReason: 'budget_exceeded', budgetCents: 500, budgetSpentCents: 510 });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    const alert = screen.getByRole('alert', { name: /Run stopped: budget cap reached/ });
    expect(alert).toHaveTextContent('This run spent $5.10 of its $5.00 cap.');
    expect(alert).toHaveTextContent('Raise the cap in the workflow and run it again.');
    expect(alert).toHaveTextContent(/Retry on a finished run starts a new run with fresh spend/);
    expect(alert).toHaveTextContent(/retrying a step in place keeps what its earlier attempts spent/);
    expect(screen.queryByRole('button', { name: /re-run/i })).not.toBeInTheDocument();
  });

  it.each(['completed', 'cancelled', 'running'])('does not alert on a %s run that carries a budget reason', (state) => {
    const run = makeRun({ state, failureReason: 'budget_exceeded', budgetCents: 500, budgetSpentCents: 510 });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.queryByText('Run stopped: budget cap reached')).not.toBeInTheDocument();
  });

  it('says an uncapped agent step stopped by the run cap stopped at its budget cap, with its message', () => {
    const message = 'Budget exceeded: this run spent $5.10 of its $5.00 cap.';
    const run = makeRun({
      state: 'failed',
      failureReason: 'budget_exceeded',
      budgetCents: 500,
      budgetSpentCents: 510,
      stepRuns: [
        buildStepRun({
          id: 101,
          state: 'failed',
          errorCategory: 'budget_exceeded',
          errorMessage: message,
          budgetStop: { scope: 'run', capCents: 500, spentCents: 510 },
        }),
      ],
    });
    renderAuthedPage(<ShowPage />, { props: seed({ run }) });

    expect(screen.getByText('Stopped at its budget cap')).toBeInTheDocument();
    expect(screen.getByText(message)).toBeInTheDocument();
    expect(screen.queryByText(/^Spent \$/)).not.toBeInTheDocument();
  });

  it.each(['running', 'completed', 'failed'])(
    'shows the run spend against its cap in the header of a %s run',
    (state) => {
      const run = makeRun({ state, budgetCents: 500, budgetSpentCents: 30 });
      renderAuthedPage(<ShowPage />, { props: seed({ run }) });

      expect(screen.getByText('Run spend')).toBeInTheDocument();
      expect(screen.getByText('$0.30 of $5.00 run budget')).toBeInTheDocument();
    },
  );

  it('shows no run spend line without a run cap', () => {
    renderAuthedPage(<ShowPage />, { props: seed() });

    expect(screen.queryByText('Run spend')).not.toBeInTheDocument();
  });

  it('shows no budget UI for a run without caps', () => {
    renderAuthedPage(<ShowPage />, { props: seed() });

    expect(screen.queryByText(/Spent \$/)).not.toBeInTheDocument();
    expect(screen.queryByText(/budget cap/i)).not.toBeInTheDocument();
  });
});

describe('Projects/WorkflowRuns/ShowPage canvas', () => {
  const STALE = 'This run used an earlier version of the workflow. States are shown on the steps that still exist.';
  const canvas = (ranCurrentVersion: boolean | null = true) => ({
    steps: [
      buildStep({ id: 1, name: 'Compile Specs', position: 1 }),
      buildStep({ id: 2, name: 'Render Output', position: 2, dependsOnStepIds: [1] }),
      buildStep({ id: 3, name: 'Publish', position: 3, dependsOnStepIds: [2] }),
    ],
    ranCurrentVersion,
    workflowId: 5,
  });
  const runWith = (renderState: WorkflowRun['stepRuns'][number]['state']) =>
    makeRun({
      state: 'running',
      workflowVersionNumbers: [3],
      stepRuns: [
        buildStepRun({ id: 101, stepId: 1, stepName: 'Compile Specs', stepPosition: 1, state: 'completed' }),
        buildStepRun({
          id: 102,
          stepId: 2,
          stepName: 'Render Output',
          stepPosition: 2,
          stepKind: 'action',
          state: renderState,
          errorMessage: renderState === 'failed' ? 'The renderer answered 500' : null,
        }),
      ],
    });
  const canvasProps = (props: Record<string, unknown> = {}) => ({
    ...seed({ run: runWith('failed'), canvas: canvas() }),
    features: { automationsCanvas: true },
    ...props,
  });
  const openCanvas = async () => {
    await userEvent.click(screen.getByRole('tab', { name: /^Canvas/ }));
    return screen.findByRole('region', { name: 'Workflow canvas' });
  };
  const stateOf = (step: string) => screen.queryByRole('group', { name: `Run state of ${step}` });

  beforeEach(() => {
    installFakeWebSocket();
  });

  it("opens a read-only canvas of the run with each step's state", async () => {
    renderAuthedPage(<ShowPage />, { props: canvasProps() });

    await openCanvas();

    expect(await screen.findByRole('group', { name: 'Run state of Compile Specs' })).toHaveTextContent(/^Completed$/);
    expect(stateOf('Render Output')).toHaveTextContent(/^Failed$/);
    expect(stateOf('Publish')).not.toBeInTheDocument();
    expect(screen.queryByText(STALE)).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Show the error of Render Output' }));
    expect(await screen.findByRole('dialog')).toHaveTextContent('The renderer answered 500');
  });

  it('offers no canvas without the canvas feature', () => {
    renderAuthedPage(<ShowPage />, { props: canvasProps({ features: {} }) });

    expect(screen.queryByRole('tab', { name: /^Canvas/ })).not.toBeInTheDocument();
  });

  it('updates the canvas when the run reloads', async () => {
    const { rerender } = renderAuthedPage(<ShowPage />, { props: canvasProps({ run: runWith('running') }) });
    await openCanvas();
    expect(await screen.findByRole('group', { name: 'Run state of Render Output' })).toHaveTextContent(/^Running$/);

    inertiaState.pageProps = { ...inertiaState.pageProps, run: runWith('completed') };
    rerender(<ShowPage />);

    expect(await screen.findByRole('group', { name: 'Run state of Render Output' })).toHaveTextContent(/^Completed$/);
  });

  it('shows the stale banner for a run of an earlier version', async () => {
    renderAuthedPage(<ShowPage />, { props: canvasProps({ canvas: canvas(false) }) });

    await openCanvas();

    expect(await screen.findByText(STALE)).toBeInTheDocument();
    expect(await screen.findByRole('group', { name: 'Run state of Compile Specs' })).toHaveTextContent(/^Completed$/);
  });

  it('does not call a run stale when no launch recorded a version', async () => {
    renderAuthedPage(<ShowPage />, {
      props: canvasProps({ run: { ...runWith('failed'), workflowVersionNumbers: [] }, canvas: canvas(null) }),
    });

    await openCanvas();

    expect(await screen.findByRole('group', { name: 'Run state of Compile Specs' })).toBeInTheDocument();
    expect(screen.queryByText(STALE)).not.toBeInTheDocument();
  });
});
