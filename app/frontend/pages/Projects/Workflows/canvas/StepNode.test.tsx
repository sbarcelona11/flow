import '@testing-library/jest-dom/vitest';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { Node, Step } from '@/types/generated';
import { buildBlock } from 'test/factories/moduleBlock';
import { buildRunnableWorkflow } from 'test/factories/runnableWorkflow';
import { buildStep } from 'test/factories/step';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { draftBlockStep, newForEachStep } from '../builderDraft';

import { buildOverlay, createOverlayStore, type OverlayStepRun, type OverlayStore } from './runOverlay';
import WorkflowCanvas from './WorkflowCanvas';

const postNavigate = vi.hoisted(() => vi.fn());
vi.mock('shared/lib/postNavigate', () => ({ postNavigate }));

const block = buildBlock({ key: 'acme/crm-read@1', label: 'CRM read' });
const blockStep: Step = { ...draftBlockStep([], block), id: 1, position: 1, name: 'Read the CRM' };

const crm = (connection: Node['connection']): Node => ({
  id: 'block:acme/crm-read@1',
  name: 'CRM read',
  category: 'Apps',
  origin: 'project',
  inPorts: {},
  outPorts: {},
  settings: {},
  effect: 'read',
  connection,
});

const show = (connection: Node['connection']) =>
  renderPage(
    <div style={{ width: 1200, height: 600 }}>
      <WorkflowCanvas
        steps={[blockStep]}
        issues={[]}
        blocks={[block]}
        dataNodes={[crm(connection)]}
        selection={null}
        readOnly
        onSelect={vi.fn()}
      />
    </div>,
  );

describe('Projects/Workflows/canvas/StepNode', () => {
  beforeEach(() => postNavigate.mockClear());

  it('says an app needs connecting and offers Connect', async () => {
    window.history.replaceState({}, '', '/company/projects/7/workflows/3?tab=builder');
    show({
      connectorId: 5,
      connectorName: 'CRM',
      state: 'needs_connection',
      connectPath: '/oauth/api_connectors/5/connect',
    });

    expect(screen.getByRole('status')).toHaveTextContent('CRM: Needs connecting');
    await userEvent.setup().click(screen.getByRole('button', { name: 'Connect CRM' }));

    expect(postNavigate).toHaveBeenCalledWith('/oauth/api_connectors/5/connect', {
      return_to: '/company/projects/7/workflows/3?tab=builder',
    });
  });

  it('hides Connect without a path', () => {
    show({ connectorId: 5, connectorName: 'CRM', state: 'waiting_review', connectPath: null });

    expect(screen.getByText('CRM: Waiting for review')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Connect/ })).not.toBeInTheDocument();
  });

  it('says a connected app is connected and shows nothing for a block with no connection', () => {
    const { unmount } = show({ connectorId: 5, connectorName: 'CRM', state: 'connected', connectPath: null });
    expect(screen.getByText('CRM: Connected')).toBeInTheDocument();
    unmount();

    show(null);
    expect(screen.queryByText(/CRM:/)).not.toBeInTheDocument();
  });

  it('names a missing secret', () => {
    show({ connectorId: 5, connectorName: 'CRM', state: 'needs_secret', connectPath: null });

    expect(screen.getByText('CRM: Needs a secret')).toBeInTheDocument();
  });

  it('shows the workflow a Run a workflow node runs, its derived effect and the outputs it collects', () => {
    const run: Step = {
      ...buildStep({ id: 3, name: 'Build the report', position: 1, kind: 'run_workflow' }),
      kindConfig: { workflowId: 7, collect: [{ stepKey: '12', outputName: 'report.md' }] },
      derivedEffect: 'send',
    };
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={[run]}
          issues={[]}
          blocks={[]}
          runnableWorkflows={[buildRunnableWorkflow({ id: 7, effect: 'send' })]}
          selection={null}
          readOnly
          onSelect={vi.fn()}
        />
      </div>,
    );

    expect(screen.getByText('Run a workflow')).toBeInTheDocument();
    expect(screen.getByText('Client report')).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Effect of the workflow it runs: Send' })).toHaveTextContent('Send');
    expect(screen.getByRole('group', { name: 'Output report.md, type aixle/string@1' })).toBeInTheDocument();
  });

  it('shows a For each node with its items in port, typed out ports and what its items cost', () => {
    const loop: Step = {
      ...newForEachStep([]),
      id: 3,
      kindConfig: {
        workflowId: 7,
        collect: [{ stepKey: '12', outputName: 'report.md' }],
        forEach: { items: {}, maxItems: 10, maxParallel: 2, onItemFailure: 'continue' },
      },
    };
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={[loop]}
          issues={[]}
          blocks={[]}
          runnableWorkflows={[buildRunnableWorkflow({ id: 7, estimate: { cents: 40, agents: false } })]}
          selection={null}
          readOnly
          onSelect={vi.fn()}
        />
      </div>,
    );

    expect(screen.getByText('For each item', { selector: 'span' })).toBeInTheDocument();
    expect(screen.getByText('Up to 10 items × about $0.40 each')).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Input items, type list' })).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Output items, type list<record>' })).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Output report.md, type list<record>' })).toBeInTheDocument();
  });

  it('says agent steps are not estimated on a For each whose workflow runs agents', () => {
    const loop: Step = {
      ...newForEachStep([]),
      id: 3,
      kindConfig: { workflowId: 7, forEach: { items: {}, maxItems: 5 } },
    };
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={[loop]}
          issues={[]}
          blocks={[]}
          runnableWorkflows={[buildRunnableWorkflow({ id: 7, estimate: { cents: 0, agents: true } })]}
          selection={null}
          readOnly
          onSelect={vi.fn()}
        />
      </div>,
    );

    expect(screen.getByText('Up to 5 items, agent steps not estimated')).toBeInTheDocument();
  });

  describe('typed ports', () => {
    const writer = buildBlock({
      key: 'acme/write@1',
      label: 'Write',
      ports: { in: { topic: 'aixle/string@1' }, out: { report: 'aixle/file@1' } },
    });
    const writeStep: Step = { ...draftBlockStep([], writer), id: 4, position: 1, name: 'Write the report' };
    const showWriter = () =>
      renderPage(
        <div style={{ width: 1200, height: 600 }}>
          <WorkflowCanvas
            steps={[writeStep]}
            issues={[]}
            blocks={[writer]}
            selection={null}
            readOnly
            onSelect={vi.fn()}
          />
        </div>,
      );

    it('shows a port as name · short type, with the full type in its label', () => {
      showWriter();

      const chip = screen.getByRole('group', { name: 'Input topic, type aixle/string@1' });
      expect(chip).toHaveTextContent(/^topic · text$/);
      expect(chip).toHaveAttribute('title', 'aixle/string@1');
      expect(screen.getByRole('group', { name: 'Output report, type aixle/file@1' })).toHaveTextContent(
        /^report · file$/,
      );
    });

    it('marks each handle with its family and shape', () => {
      showWriter();

      const input = screen.getByTestId('handle:4:in:topic');
      expect(input).toHaveAttribute('data-family', 'text');
      expect(input).toHaveAttribute('data-shape', 'circle');
      expect(input).toHaveAttribute('data-list', 'false');
      const output = screen.getByTestId('handle:4:out:report');
      expect(output).toHaveAttribute('data-family', 'file');
      expect(output).toHaveAttribute('data-shape', 'tab');
    });
  });

  describe('run state', () => {
    const overlayStore = (state: OverlayStepRun['state']) => {
      const store = createOverlayStore();
      const stepRuns = [1, 2].map((id): OverlayStepRun => ({
        id,
        stepId: 1,
        stepName: 'Read the CRM',
        state: id === 2 ? state : 'failed',
        errorMessage: null,
        awaitedReviewers: [],
        startedAt: null,
        completedAt: null,
      }));
      store.set(
        buildOverlay({ runId: 7, live: false, stepRuns, assets: [], drawnStepIds: new Set([1]), stale: false }),
      );
      return store;
    };
    const showRun = (store?: OverlayStore) =>
      renderPage(
        <div style={{ width: 1200, height: 600 }}>
          <WorkflowCanvas
            steps={[blockStep]}
            issues={[]}
            blocks={[block]}
            selection={null}
            readOnly
            onSelect={vi.fn()}
            overlayStore={store}
          />
        </div>,
      );

    it("puts the step's run state in words in the node's description", () => {
      showRun(overlayStore('completed'));

      expect(screen.getByRole('group', { name: 'Run state of Read the CRM' })).toHaveTextContent(
        'Completed · attempt 2',
      );
      expect(screen.getByRole('group', { name: /Read the CRM, 0 problems$/ })).toHaveAccessibleDescription(
        /^Completed, attempt 2\. Press Enter/,
      );
    });

    it('draws no strip without an overlay', () => {
      showRun();

      expect(screen.queryByRole('group', { name: /^Run state of/ })).not.toBeInTheDocument();
      expect(screen.getByRole('group', { name: /Read the CRM, 0 problems$/ })).toHaveAccessibleDescription(
        /^Press Enter/,
      );
    });
  });

  it('shows the effect of the workflow it runs now, not the one saved with the step', () => {
    const run: Step = {
      ...buildStep({ id: 3, name: 'Build the report', position: 1, kind: 'run_workflow' }),
      kindConfig: { workflowId: 7 },
      derivedEffect: 'read',
    };
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={[run]}
          issues={[]}
          blocks={[]}
          runnableWorkflows={[buildRunnableWorkflow({ id: 7, effect: 'send' })]}
          selection={null}
          readOnly
          onSelect={vi.fn()}
        />
      </div>,
    );

    expect(screen.getByRole('group', { name: 'Effect of the workflow it runs: Send' })).toBeInTheDocument();
  });
});
