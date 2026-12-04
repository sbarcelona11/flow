import '@testing-library/jest-dom/vitest';
import { notifications } from '@mantine/notifications';
import { type ReactNode, useState } from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import type { CompanyBlock, ModuleBlock, Node, Step } from '@/types/generated';
import { buildAixleBlock } from 'test/factories/aixleBlock';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildNode } from 'test/factories/node';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { flowPane, flowToScreen, flowViewport, reportResizes } from 'test/reactFlowEnvironment';
import { act, fireEvent, renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import type { ReviewerOptions } from '../ApprovalReviewersField';
import { BLOCK_DRAG_TYPE } from '../BlockLibrary';
import { draftBlockStep, draftStep, withDependency } from '../builderDraft';
import type { IssueFix, WorkflowIssue } from '../dataFlow';
import { type Blocks, projectBlocks } from '../useBlocks';
import type { InsertOptions } from '../useCompositeInsertion';

import { autoLayout, LAYER_GAP, NODE_WIDTH } from './layout';
import { buildOverlay, createOverlayStore, type OverlayStepRun, type OverlayStore } from './runOverlay';
import type { StartOutput } from './useStartOutputs';
import WorkflowCanvas from './WorkflowCanvas';

const fitViewSpy = vi.hoisted(() => vi.fn());
const updateInternalsSpy = vi.hoisted(() => vi.fn());
vi.mock('@xyflow/react', async (importOriginal) => {
  const original = await importOriginal<typeof import('@xyflow/react')>();
  const { useMemo } = await import('react');
  return {
    ...original,
    useUpdateNodeInternals: () => {
      const update = original.useUpdateNodeInternals();
      return useMemo(
        () => (id: Parameters<typeof update>[0]) => {
          updateInternalsSpy(id);
          update(id);
        },
        [update],
      );
    },
    useReactFlow: () => {
      const flow = original.useReactFlow();
      return useMemo(
        () => ({
          ...flow,
          fitView: (options?: Parameters<typeof flow.fitView>[0]) => {
            fitViewSpy(options);
            return flow.fitView(options);
          },
        }),
        [flow],
      );
    },
  };
});

const step = (id: number, name: string, patch: Partial<Step> = {}): Step => ({
  ...draftStep([], name),
  id,
  position: id,
  ...patch,
});

const block = (key: string, ports: ModuleBlock['ports']): ModuleBlock => ({
  key,
  label: key,
  executor: 'action',
  config: {},
  origin: 'web',
  reviewState: 'reviewed',
  status: 'valid',
  reason: null,
  unresolved: false,
  effect: 'read',
  description: null,
  composite: null,
  source: 'project',
  version: 1,
  fromPackage: null,
  available: true,
  unavailableReason: null,
  outputFile: null,
  ports,
  target: {
    type: 'wrapper',
    connection: null,
    operation: 'x',
    name: 'x',
    mcpServerId: null,
    tool: null,
    toolId: 1,
    apiOperationId: null,
  },
});
const fetchBlock = block('fetch', { in: {}, out: { rows: 'list<row>' } });
const sendBlock = block('send', { in: { row: 'row' }, out: {} });

const steps = [
  step(1, 'Draft spec'),
  step(2, 'Approve spec', {
    kind: 'approval',
    kindConfig: { timeoutSeconds: 7200, onTimeout: 'skip' },
    dependsOnStepIds: [1],
  }),
  step(3, 'Cool off', { kind: 'wait', kindConfig: { delaySeconds: 3600 }, dependsOnStepIds: [2] }),
];

function showCanvas(overrides: { issues?: WorkflowIssue[]; onSelect?: (id: number | null) => void } = {}) {
  const onSelect = overrides.onSelect ?? vi.fn();
  renderPage(
    <div style={{ width: 1200, height: 600 }}>
      <WorkflowCanvas
        steps={steps}
        issues={overrides.issues ?? []}
        blocks={[]}
        selection={null}
        readOnly
        onSelect={onSelect}
      />
    </div>,
  );
  return onSelect;
}

describe('Projects/Workflows/canvas/WorkflowCanvas', () => {
  it('names each node by kind, name, what it runs after and its problems', () => {
    showCanvas();

    expect(screen.getByRole('region', { name: 'Workflow canvas' })).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Session Draft spec, 0 problems' })).toBeInTheDocument();
    expect(
      screen.getByRole('group', { name: 'Approval Approve spec, runs after Draft spec, 0 problems' }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole('group', { name: 'Wait Cool off, runs after Approve spec, 0 problems' }),
    ).toBeInTheDocument();
  });

  it('summarises approval and wait steps and shows the first problem as text', () => {
    showCanvas({
      issues: [
        {
          severity: 'error',
          code: 'missing_input',
          stepKey: '2',
          field: 'instructions',
          message: 'No output named plan.',
        },
      ],
    });

    const approval = screen.getByRole('group', { name: 'Approval Approve spec, runs after Draft spec, 1 problem' });
    expect(approval).toHaveTextContent('Times out after 2 h, then skips');
    expect(approval).toHaveTextContent('No output named plan.');
    expect(screen.getByRole('group', { name: 'Wait Cool off, runs after Approve spec, 0 problems' })).toHaveTextContent(
      'Waits 1 h',
    );
  });

  it('an approval node names its reviewers', () => {
    const named = [
      step(2, 'Approve spec', {
        kind: 'approval',
        kindConfig: {
          timeoutSeconds: 7200,
          onTimeout: 'skip',
          reviewers: [
            { type: 'user', id: 5 },
            { type: 'team', id: 2 },
            { type: 'user', id: 99 },
          ],
        },
      }),
    ];
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={named}
          issues={[]}
          blocks={[]}
          selection={null}
          readOnly
          onSelect={vi.fn()}
          reviewerOptions={{ users: [{ id: 5, name: 'Ana' }], teams: [{ id: 2, name: 'Legal' }] }}
        />
      </div>,
    );

    expect(screen.getByRole('group', { name: /^Approval Approve spec/ })).toHaveTextContent(
      'Reviewers: Ana, Team: Legal, someone',
    );
  });

  it('data nodes say what they do instead of "No target yet"', () => {
    const data = [
      step(1, 'Shape', {
        kind: 'action',
        kindConfig: { target: 'transform', expression: '\n  sum(rows[].amount)\nmore' },
      }),
      step(2, 'Empty transform', { kind: 'action', kindConfig: { target: 'transform', expression: '' } }),
      step(3, 'Fetch', {
        kind: 'action',
        kindConfig: { target: 'http_request', arguments: { url: 'https://api.example.com/items?page=2' } },
      }),
      step(4, 'Blank fetch', {
        kind: 'action',
        kindConfig: { target: 'http_request', arguments: { url: 'https://' } },
      }),
      step(5, 'Tool', { kind: 'action', kindConfig: { target: 'mcp_tool', tool: 'send' } }),
      step(6, 'Templated fetch', {
        kind: 'action',
        kindConfig: { target: 'http_request', arguments: { url: 'https://{{context:host}}/items' } },
      }),
    ];
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas steps={data} issues={[]} blocks={[]} selection={null} readOnly onSelect={vi.fn()} />
      </div>,
    );

    const text = (name: string) => screen.getByRole('group', { name: new RegExp(`^Action ${name}`) });
    expect(text('Shape')).toHaveTextContent('sum(rows[].amount)');
    expect(text('Empty transform')).toHaveTextContent('JMESPath transform');
    expect(text('Fetch')).toHaveTextContent('GET api.example.com/items');
    expect(text('Blank fetch')).toHaveTextContent('No URL yet');
    expect(text('Tool')).toHaveTextContent('send');
    expect(text('Templated fetch')).toHaveTextContent('https://{{context:host}}/items');
    expect(text('Templated fetch')).not.toHaveTextContent('No URL yet');
    expect(screen.queryByText('No target yet')).not.toBeInTheDocument();
  });

  it('shows a cap chip as plain text on a capped agent step and on none else', () => {
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={[
            step(1, 'Draft spec', { budgetCents: 150 }),
            step(2, 'Approve spec', { kind: 'approval', budgetCents: 100, dependsOnStepIds: [1] }),
            step(3, 'Plain'),
          ]}
          issues={[]}
          blocks={[]}
          selection={null}
          readOnly
          onSelect={vi.fn()}
        />
      </div>,
    );

    const chip = screen.getByRole('group', { name: 'Budget cap $1.50' });
    expect(chip).toHaveTextContent('Cap $1.50');
    expect(screen.getAllByText(/^Cap \$/)).toHaveLength(1);
  });

  it('selects the focused node on Enter', async () => {
    const onSelect = showCanvas();

    screen.getByRole('group', { name: 'Wait Cool off, runs after Approve spec, 0 problems' }).focus();
    await userEvent.keyboard('{Enter}');

    expect(onSelect).toHaveBeenCalledWith(3);
  });

  it('selects a node on click', async () => {
    const onSelect = showCanvas();

    // userEvent's mousedown has no `view`, which React Flow's d3-zoom pan handler needs in jsdom.
    fireEvent.click(screen.getByRole('group', { name: 'Session Draft spec, 0 problems' }));

    expect(onSelect).toHaveBeenCalledWith(1);
  });

  it('offers no way to delete a step while read-only', async () => {
    const onSelect = showCanvas();

    screen.getByRole('group', { name: 'Session Draft spec, 0 problems' }).focus();
    await userEvent.keyboard('{Delete}');

    expect(screen.queryByRole('button', { name: /delete|remove/i })).not.toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Session Draft spec, 0 problems' })).toBeInTheDocument();
    expect(onSelect).not.toHaveBeenCalled();
  });
});

const nodeName = (kind: string, name: string, after = '', problems = 0) =>
  `${kind} ${name}${after ? `, runs after ${after}` : ''}, ${problems} ${problems === 1 ? 'problem' : 'problems'}`;

interface HostProps {
  initial: Step[];
  readOnly?: boolean;
  blocks?: ModuleBlock[];
  issues?: WorkflowIssue[];
  selected?: number | null;
  onStepsChange?: (updater: (steps: Step[]) => Step[]) => void;
  onRequestDelete?: (id: number) => void;
  announce?: (message: string) => void;
  actionsEnabled?: boolean;
  blocksStatus?: 'idle' | 'loading' | 'ready' | 'error';
  onWantBlocks?: () => void;
  fixLabel?: (fix: IssueFix) => string | null;
  onInsertComposite?: (
    block: ModuleBlock,
    at: { x: number; y: number },
    after?: number | null,
    options?: InsertOptions,
  ) => void;
  /** The steps an insertion puts in the draft, as the builder's expansion would; without it nothing is added. */
  expandComposite?: (block: ModuleBlock) => Step[];
  library?: Blocks;
  onInstallBlock?: (entry: CompanyBlock, insert: (block: ModuleBlock) => void) => void;
  projectId?: number | null;
  startOutputs?: StartOutput[];
  startError?: boolean;
  onRetryStart?: () => void;
  onSelect?: (id: number | null) => void;
  dataNodes?: Node[];
  reviewerOptions?: ReviewerOptions;
  overlayStore?: OverlayStore;
  staleBanner?: ReactNode;
}

/** The builder's side of the contract: the draft and the selection live here, the canvas edits them. */
function Host({ initial, readOnly = false, blocks = [], issues = [], selected = null, ...spies }: HostProps) {
  const [draft, setDraft] = useState(initial);
  const [selectedId, setSelectedId] = useState<number | null>(selected);
  const sorted = [...draft].sort((a, b) => a.position - b.position);
  return (
    <>
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={sorted}
          issues={issues}
          blocks={blocks}
          blocksStatus={spies.blocksStatus}
          actionsEnabled={spies.actionsEnabled}
          onWantBlocks={spies.onWantBlocks}
          selection={selectedId == null ? null : { mode: 'session', sessionId: selectedId }}
          readOnly={readOnly}
          onSelect={(id) => {
            spies.onSelect?.(id);
            setSelectedId(id);
          }}
          onStepsChange={(updater) => {
            spies.onStepsChange?.(updater);
            setDraft(updater);
          }}
          onRequestDelete={spies.onRequestDelete}
          announce={spies.announce}
          fixLabel={spies.fixLabel}
          onInsertComposite={
            spies.onInsertComposite &&
            ((...args: Parameters<NonNullable<HostProps['onInsertComposite']>>) => {
              spies.onInsertComposite?.(...args);
              const [block, , , options] = args;
              const expanded = spies.expandComposite?.(block);
              if (!expanded) return;
              setDraft((prev) => [...prev, ...expanded]);
              options?.then?.(expanded);
            })
          }
          library={spies.library}
          onInstallBlock={spies.onInstallBlock}
          projectId={spies.projectId}
          dataNodes={spies.dataNodes}
          reviewerOptions={spies.reviewerOptions}
          overlayStore={spies.overlayStore}
          staleBanner={spies.staleBanner}
          startOutputs={spies.startOutputs}
          startError={spies.startError}
          onRetryStart={spies.onRetryStart}
          onFix={(stepId, fix) => {
            if (fix.kind !== 'add_dependency') return;
            const dependency = draft.find((s) => String(s.id) === fix.stepKey);
            if (dependency) setDraft((prev) => withDependency(prev, stepId, dependency.id) ?? prev);
          }}
        />
      </div>
      <button type="button" onClick={() => setSelectedId(1)}>
        Select Draft spec
      </button>
      <button type="button">Elsewhere</button>
      <button type="button" onClick={() => setDraft((prev) => prev.filter((s) => s.id !== 2))}>
        Remove second
      </button>
      <p>{`Selected: ${draft.find((s) => s.id === selectedId)?.name ?? 'none'}`}</p>
      <ul aria-label="Draft positions">
        {draft.map((s) => (
          <li
            key={s.id}
          >{`${s.name}: ${s.canvasPosition ? `${s.canvasPosition.x},${s.canvasPosition.y}` : 'auto'}`}</li>
        ))}
      </ul>
    </>
  );
}

const draftPosition = (name: string) =>
  within(screen.getByRole('list', { name: 'Draft positions' }))
    .getByText(new RegExp(`^${name}: `))
    .textContent?.split(': ')[1];

const editable = [...steps, step(4, 'Extra')];

describe('Projects/Workflows/canvas/WorkflowCanvas editing', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  it('moves a selected node with the arrow keys and writes the draft once, on key-up', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(<Host initial={editable} onStepsChange={onStepsChange} announce={announce} />);

    // One instance, so the held key is still down when the next call releases it.
    const user = userEvent.setup();
    screen.getByRole('group', { name: nodeName('Session', 'Extra') }).focus();
    await user.keyboard('{Enter}');
    await user.keyboard('{ArrowRight>}');
    expect(onStepsChange).not.toHaveBeenCalled();
    await user.keyboard('{/ArrowRight}');

    const auto = autoLayout(editable).get(4);
    expect(onStepsChange).toHaveBeenCalledTimes(1);
    expect(draftPosition('Extra')).toBe(`${(auto?.x ?? 0) + 5},${auto?.y}`);
    // The first move stores every position, so the others stay where they were drawn.
    expect(draftPosition('Draft spec')).toBe(`${autoLayout(editable).get(1)?.x},${autoLayout(editable).get(1)?.y}`);
    expect(announce).toHaveBeenCalledWith('Extra moved');
  });

  it('connects through the Run after menu, offering no step that would close a loop', async () => {
    const announce = vi.fn();
    renderPage(<Host initial={editable} selected={1} announce={announce} />);

    await userEvent.click(screen.getByRole('button', { name: 'Run Draft spec after…' }));
    const menu = await screen.findByRole('menu');

    // Approve spec and Cool off already run after Draft spec, directly or not.
    expect(
      within(menu)
        .getAllByRole('menuitem')
        .map((item) => item.textContent),
    ).toEqual(['Extra']);
    await userEvent.click(within(menu).getByRole('menuitem', { name: 'Extra' }));

    expect(await screen.findByRole('group', { name: nodeName('Session', 'Draft spec', 'Extra') })).toBeInTheDocument();
    expect(await screen.findByLabelText('Draft spec runs after Extra')).toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith('Draft spec now runs after Extra');
  });

  it('asks the builder to delete a selected node and leaves the draft alone', async () => {
    const onRequestDelete = vi.fn();
    renderPage(<Host initial={editable} onRequestDelete={onRequestDelete} />);

    screen.getByRole('group', { name: nodeName('Wait', 'Cool off', 'Approve spec') }).focus();
    await userEvent.keyboard('{Enter}{Delete}');

    expect(onRequestDelete).toHaveBeenCalledWith(3);
    expect(screen.getByRole('group', { name: nodeName('Wait', 'Cool off', 'Approve spec') })).toBeInTheDocument();
  });

  it('removes a dependency from its edge button', async () => {
    const announce = vi.fn();
    renderPage(<Host initial={editable} announce={announce} />);

    fireEvent.click(await screen.findByLabelText('Approve spec runs after Draft spec'));
    await userEvent.click(await screen.findByRole('button', { name: /Remove dependency/ }));

    expect(await screen.findByRole('group', { name: nodeName('Approval', 'Approve spec') })).toBeInTheDocument();
    expect(screen.queryByLabelText('Approve spec runs after Draft spec')).not.toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith('Approve spec no longer runs after Draft spec');
  });

  it('removes the branch with its edge', async () => {
    const check = step(5, 'Check', {
      kind: 'action',
      kindConfig: { target: 'condition', expression: 'ok', arguments: {} },
    });
    const post = step(6, 'Post', {
      dependsOnStepIds: [5],
      branchDependencies: { '5': 'then' },
    });
    const draft = [check, post];
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(<Host initial={draft} actionsEnabled onStepsChange={onStepsChange} announce={announce} />);

    expect(screen.getByLabelText('Then branch of Check')).toBeInTheDocument();
    expect(screen.getByLabelText('Else branch of Check')).toBeInTheDocument();
    const edge = await screen.findByLabelText('Post runs after Check on the then branch');
    expect(screen.getByText('then', { selector: '[data-testid^="edge-label:"]' })).toBeInTheDocument();

    fireEvent.click(edge);
    await userEvent.click(await screen.findByRole('button', { name: /Remove dependency/ }));

    expect(screen.queryByLabelText('Post runs after Check on the then branch')).not.toBeInTheDocument();
    const [updater] = onStepsChange.mock.calls[0] as [(steps: Step[]) => Step[]];
    expect(updater(draft)[1]).toMatchObject({ dependsOnStepIds: [], branchDependencies: null });
    expect(announce).toHaveBeenCalledWith('Post no longer runs after Check');
  });

  it('removes the selected dependency with Delete', async () => {
    renderPage(<Host initial={editable} />);

    const edge = await screen.findByLabelText('Approve spec runs after Draft spec');
    fireEvent.click(edge);
    edge.focus();
    await userEvent.keyboard('{Delete}');

    expect(await screen.findByRole('group', { name: nodeName('Approval', 'Approve spec') })).toBeInTheDocument();
  });

  it('tidies up: every step gets its auto-layout position', async () => {
    const scattered = editable.map((s, i) => ({ ...s, canvasPosition: { x: 900 - i * 7, y: 400 + i * 3 } }));
    renderPage(<Host initial={scattered} />);

    await userEvent.click(screen.getByRole('button', { name: 'Tidy up' }));

    const auto = autoLayout(editable);
    for (const s of editable) expect(draftPosition(s.name)).toBe(`${auto.get(s.id)?.x},${auto.get(s.id)?.y}`);
  });

  it('exposes no editing controls while read-only, whatever the host passes', async () => {
    const onStepsChange = vi.fn();
    const onRequestDelete = vi.fn();
    renderPage(
      <Host initial={editable} readOnly selected={1} onStepsChange={onStepsChange} onRequestDelete={onRequestDelete} />,
    );

    expect(screen.queryByRole('button', { name: 'Tidy up' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Run .* after…/ })).not.toBeInTheDocument();
    screen.getByRole('group', { name: nodeName('Session', 'Draft spec') }).focus();
    await userEvent.keyboard('{Enter}{ArrowRight}{Delete}');
    fireEvent.click(await screen.findByLabelText('Approve spec runs after Draft spec'));

    expect(screen.queryByRole('button', { name: /Remove dependency/ })).not.toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
    expect(onRequestDelete).not.toHaveBeenCalled();
  });

  it('highlights the selected node and follows a selection made elsewhere', async () => {
    renderPage(<Host initial={editable} selected={2} />);
    expect(screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') })).toHaveClass(
      'selected',
    );
    expect(screen.getByRole('group', { name: nodeName('Session', 'Draft spec') })).not.toHaveClass('selected');

    await userEvent.click(screen.getByRole('button', { name: 'Select Draft spec' }));

    expect(screen.getByRole('group', { name: nodeName('Session', 'Draft spec') })).toHaveClass('selected');
    expect(screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') })).not.toHaveClass(
      'selected',
    );
  });

  it('acts on the delete key only while focus is inside the canvas', async () => {
    const onStepsChange = vi.fn();
    const onRequestDelete = vi.fn();
    renderPage(
      <Host initial={editable} selected={2} onStepsChange={onStepsChange} onRequestDelete={onRequestDelete} />,
    );
    fireEvent.click(await screen.findByLabelText('Approve spec runs after Draft spec'));

    screen.getByRole('button', { name: 'Elsewhere' }).focus();
    await userEvent.keyboard('{Delete}{Backspace}');

    expect(onStepsChange).not.toHaveBeenCalled();
    expect(onRequestDelete).not.toHaveBeenCalled();
  });

  it('deletes the focused node, not just any selected one, with Backspace', async () => {
    const onRequestDelete = vi.fn();
    renderPage(<Host initial={editable} selected={1} onRequestDelete={onRequestDelete} />);

    screen.getByRole('group', { name: nodeName('Wait', 'Cool off', 'Approve spec') }).focus();
    await userEvent.keyboard('{Enter}{Backspace}');

    expect(onRequestDelete).toHaveBeenCalledWith(3);
  });

  it('does not reselect a removed dependency when it is added again', async () => {
    renderPage(<Host initial={editable} selected={2} />);
    fireEvent.click(await screen.findByLabelText('Approve spec runs after Draft spec'));
    await userEvent.click(await screen.findByRole('button', { name: /Remove dependency/ }));
    await screen.findByRole('group', { name: nodeName('Approval', 'Approve spec') });

    await userEvent.click(screen.getByRole('button', { name: 'Run Approve spec after…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Draft spec' }));

    expect(await screen.findByLabelText('Approve spec runs after Draft spec')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Remove dependency/ })).not.toBeInTheDocument();
  });

  it('keeps keyboard focus in the canvas after a dependency is removed', async () => {
    renderPage(<Host initial={editable} />);
    fireEvent.click(await screen.findByLabelText('Approve spec runs after Draft spec'));
    await userEvent.click(await screen.findByRole('button', { name: /Remove dependency/ }));

    await screen.findByRole('group', { name: nodeName('Approval', 'Approve spec') });
    expect(screen.getByRole('region', { name: 'Workflow canvas' })).toHaveFocus();
  });

  it('says there is nothing to choose in an empty Run after menu', async () => {
    renderPage(<Host initial={steps} selected={1} />);

    await userEvent.click(screen.getByRole('button', { name: 'Run Draft spec after…' }));

    expect(await screen.findByRole('menuitem', { name: 'No other step can come first' })).toBeInTheDocument();
  });

  it('describes keys that exist: Delete only when editable, and no second move announcement', async () => {
    const { unmount } = renderPage(<Host initial={editable} selected={1} />);
    const node = screen.getByRole('group', { name: nodeName('Session', 'Draft spec') });
    expect(node).toHaveAccessibleDescription(/Delete/);
    node.focus();
    await userEvent.keyboard('{Enter}{ArrowRight}');
    expect(screen.queryByText(/Moved selected node/)).not.toBeInTheDocument();
    unmount();

    renderPage(<Host initial={editable} readOnly />);
    expect(screen.getByRole('group', { name: nodeName('Session', 'Draft spec') })).not.toHaveAccessibleDescription(
      /delete/i,
    );
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas large graphs and overview', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const many = (count: number) => Array.from({ length: count }, (_, i) => step(i + 1, `Step ${i + 1}`));

  it('shows the overview map above 30 nodes only', () => {
    const { unmount } = renderPage(<Host initial={many(30)} />);
    expect(screen.queryByLabelText('Workflow overview')).not.toBeInTheDocument();
    unmount();

    renderPage(<Host initial={many(31)} />);
    expect(screen.getByLabelText('Workflow overview')).toBeInTheDocument();
  });

  it('keeps every node in the Tab order once focus is inside a large canvas', async () => {
    renderPage(<Host initial={many(61)} />);
    const first = await screen.findByRole('group', { name: nodeName('Session', 'Step 1') });

    // Only the nodes in the viewport are in the DOM until focus enters the canvas.
    expect(screen.queryByRole('group', { name: nodeName('Session', 'Step 61') })).not.toBeInTheDocument();
    act(() => first.focus());

    expect(await screen.findByRole('group', { name: nodeName('Session', 'Step 61') })).toBeInTheDocument();
  });

  it('marks an edge whose output type does not match', async () => {
    const base = { ...draftBlockStep([], fetchBlock), position: 1, id: 1 };
    const target = draftBlockStep([], sendBlock);
    const consumer = {
      ...target,
      id: 2,
      position: 2,
      dependsOnStepIds: [1],
      kindConfig: { ...target.kindConfig, arguments: { row: '{{output:1:rows.json}}' } },
    };
    renderPage(
      <Host
        initial={[base, consumer]}
        blocks={[fetchBlock, sendBlock]}
        issues={[
          {
            severity: 'error',
            code: 'type_mismatch',
            stepKey: '2',
            field: 'arguments.row',
            message: 'list<row> is not row',
          },
        ]}
      />,
    );

    expect(await screen.findByLabelText(/feeds .*, output type does not match/)).toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas connecting by drag', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => {
    restoreResizeObserver();
    vi.restoreAllMocks();
    notifications.clean();
  });

  // jsdom has no hit testing: the drop target is whatever the test says is under the pointer.
  async function drag(from: string, to: string) {
    const target = await screen.findByTestId(to);
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => target });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [target] });
    fireEvent.mouseDown(await screen.findByTestId(from), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, { clientX: 50, clientY: 50 });
    fireEvent.mouseUp(document, { clientX: 50, clientY: 50 });
  }

  it('connects out to in as "runs after"', async () => {
    const onStepsChange = vi.fn();
    renderPage(<Host initial={editable} onStepsChange={onStepsChange} />);

    await drag('handle:4:out', 'handle:1:in');

    expect(await screen.findByRole('group', { name: nodeName('Session', 'Draft spec', 'Extra') })).toBeInTheDocument();
  });

  it('connects a then handle to a step as that branch, and an else drop on it switches the branch', async () => {
    const check = step(5, 'Check', {
      kind: 'action',
      kindConfig: { target: 'condition', expression: 'ok', arguments: {} },
    });
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host initial={[...editable, check]} actionsEnabled onStepsChange={onStepsChange} announce={announce} />,
    );

    await drag('handle:5:branch:then', 'handle:4:in');

    expect(await screen.findByLabelText('Extra runs after Check on the then branch')).toBeInTheDocument();
    const [updater] = onStepsChange.mock.calls[0] as [(steps: Step[]) => Step[]];
    expect(updater([...editable, check]).find((s) => s.id === 4)).toMatchObject({
      dependsOnStepIds: [5],
      branchDependencies: { '5': 'then' },
    });
    expect(announce).toHaveBeenCalledWith('Extra now runs after Check on the then branch');

    await drag('handle:5:branch:else', 'handle:4:in');

    expect(await screen.findByLabelText('Extra runs after Check on the else branch')).toBeInTheDocument();
  });

  it('explains a repeated branch through the drop, not as a second edit', async () => {
    const check = step(5, 'Check', {
      kind: 'action',
      kindConfig: { target: 'condition', expression: 'ok', arguments: {} },
    });
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    const taken = step(4, 'Extra', { dependsOnStepIds: [5], branchDependencies: { '5': 'then' } });
    renderPage(
      <Host initial={[...steps, taken, check]} actionsEnabled onStepsChange={onStepsChange} announce={announce} />,
    );

    await drag('handle:5:branch:then', 'handle:4:in');

    await waitFor(() => expect(announce).toHaveBeenCalledWith('Extra already runs after Check'));
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('refuses a then branch that would loop and edits nothing', async () => {
    const check = step(5, 'Check', {
      kind: 'action',
      kindConfig: { target: 'condition', expression: 'ok', arguments: {} },
      dependsOnStepIds: [4],
    });
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host initial={[...editable, check]} actionsEnabled onStepsChange={onStepsChange} announce={announce} />,
    );

    await drag('handle:5:branch:then', 'handle:4:in');

    await waitFor(() => expect(announce).toHaveBeenCalledWith(expect.stringContaining('loop back on itself')));
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('connects from an in handle to an out handle the same way round', async () => {
    renderPage(<Host initial={editable} />);

    await drag('handle:1:in', 'handle:4:out');

    expect(await screen.findByRole('group', { name: nodeName('Session', 'Draft spec', 'Extra') })).toBeInTheDocument();
  });

  it('only explains a refused drop that started on an in handle, and edits nothing', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(<Host initial={editable} onStepsChange={onStepsChange} announce={announce} />);

    // Cool off runs after Draft spec; "Draft spec runs after Cool off" would loop.
    await drag('handle:1:in', 'handle:3:out');

    await waitFor(() => expect(announce).toHaveBeenCalledWith(expect.stringContaining('loop back on itself')));
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('names an existing dependency as such, not as a loop', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(<Host initial={editable} onStepsChange={onStepsChange} announce={announce} />);

    await drag('handle:2:in', 'handle:1:out');

    await waitFor(() => expect(announce).toHaveBeenCalledWith('Approve spec already runs after Draft spec'));
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it.each([
    ['handle:1:out', 'handle:4:out'],
    ['handle:1:in', 'handle:4:in'],
  ])('does nothing but explain when %s is dropped on %s', async (from, to) => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(<Host initial={editable} onStepsChange={onStepsChange} announce={announce} />);

    await drag(from, to);

    await waitFor(() =>
      expect(announce).toHaveBeenCalledWith('Connect a step’s out handle to another step’s in handle'),
    );
    expect(onStepsChange).not.toHaveBeenCalled();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas palette', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const palette = () => screen.getByRole('list', { name: 'Steps' });
  const flagged = { actionsEnabled: true, blocksStatus: 'ready' } as const;

  it('adds an approval to the right of the selected step, running after it, selected, focused and announced', async () => {
    const announce = vi.fn();
    renderPage(<Host initial={editable} selected={1} announce={announce} />);

    await userEvent.click(within(palette()).getByRole('button', { name: 'Approval' }));

    const added = await screen.findByRole('group', { name: nodeName('Approval', 'Approval 5', 'Draft spec') });
    expect(screen.getByText('Selected: Approval 5')).toBeInTheDocument();
    await waitFor(() => expect(added).toHaveFocus());
    expect(announce).toHaveBeenCalledWith('Approval 5 added, runs after Draft spec');
    const [x, y] = (draftPosition('Approval 5') ?? '').split(',').map(Number);
    expect(x).toBe((autoLayout(editable).get(1)?.x ?? 0) + 360);
    // Approve spec already sits in that column, so the new step moves down to a free row.
    expect(`${x},${y}`).not.toBe(draftPosition('Approve spec'));
  });

  it('keeps the steps that were laid out automatically where they were drawn', async () => {
    renderPage(<Host initial={editable} selected={1} />);

    await userEvent.click(within(palette()).getByRole('button', { name: 'Wait' }));

    await screen.findByRole('group', { name: nodeName('Wait', 'Wait 5', 'Draft spec') });
    const laid = autoLayout(editable);
    for (const [id, name] of [
      [1, 'Draft spec'],
      [2, 'Approve spec'],
      [3, 'Cool off'],
      [4, 'Extra'],
    ] as const)
      expect(draftPosition(name)).toBe(`${laid.get(id)?.x},${laid.get(id)?.y}`);
  });

  it('adds a step that runs after nothing when no step is selected', async () => {
    renderPage(<Host initial={editable} />);

    await userEvent.click(within(palette()).getByRole('button', { name: 'Session' }));

    expect(await screen.findByRole('group', { name: nodeName('Session', 'Session 5') })).toBeInTheDocument();
    expect(screen.getByText('Selected: Session 5')).toBeInTheDocument();
    expect(draftPosition('Session 5')).not.toBe('auto');
  });

  it('does not put the new step on top of another one', async () => {
    renderPage(<Host initial={editable} selected={1} />);

    await userEvent.click(within(palette()).getByRole('button', { name: 'Approval' }));
    await userEvent.click(within(palette()).getByRole('button', { name: 'Wait' }));
    await screen.findByRole('group', { name: nodeName('Wait', 'Wait 6', 'Approval 5') });

    const where = (name: string) => draftPosition(name);
    expect(where('Wait 6')).not.toBe(where('Approval 5'));
  });

  it('creates the block action step the list view creates, from a block entry', async () => {
    const onWantBlocks = vi.fn();
    const blocks = [{ ...fetchBlock, label: 'Fetch rows' }];
    renderPage(<Host initial={editable} selected={1} blocks={blocks} onWantBlocks={onWantBlocks} {...flagged} />);

    await userEvent.click(screen.getByRole('button', { name: /^Fetch rows/ }));

    expect(onWantBlocks).toHaveBeenCalled();
    const expected = draftBlockStep(editable, blocks[0]);
    expect(
      await screen.findByRole('group', { name: nodeName('Action', 'Fetch rows', 'Draft spec') }),
    ).toBeInTheDocument();
    expect(screen.getByText(`Selected: ${expected.name}`)).toBeInTheDocument();
  });

  it('offers Action only with the flag', () => {
    renderPage(<Host initial={editable} />);

    expect(within(palette()).queryByRole('button', { name: 'Action' })).not.toBeInTheDocument();
    expect(screen.queryByRole('list', { name: 'Blocks' })).not.toBeInTheDocument();
  });

  it('has no palette while read-only', () => {
    renderPage(<Host initial={editable} readOnly {...flagged} />);

    expect(screen.queryByRole('list', { name: 'Steps' })).not.toBeInTheDocument();
    expect(screen.queryByRole('textbox', { name: 'Search blocks' })).not.toBeInTheDocument();
  });

  it('keeps Delete on a palette button from removing the selected dependency', async () => {
    const onRequestDelete = vi.fn();
    renderPage(<Host initial={editable} selected={1} onRequestDelete={onRequestDelete} />);

    within(palette()).getByRole('button', { name: 'Wait' }).focus();
    await userEvent.keyboard('{Delete}');

    expect(onRequestDelete).not.toHaveBeenCalled();
  });

  it('adds an approval before a send action from its menu', async () => {
    const send = step(5, 'Send mail', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', tool: 'send', effect: 'send', arguments: {}, outputName: 'result' },
      dependsOnStepIds: [1],
    });
    const announce = vi.fn();
    renderPage(<Host initial={[steps[0], send]} selected={5} announce={announce} />);

    await userEvent.click(await screen.findByRole('button', { name: 'Run Send mail after…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Add approval before' }));

    expect(
      await screen.findByRole('group', { name: nodeName('Approval', 'Approve Send mail', 'Draft spec') }),
    ).toBeInTheDocument();
    expect(
      await screen.findByRole('group', { name: /^Action Send mail, runs after .*Approve Send mail/ }),
    ).toBeInTheDocument();
    expect(screen.getByText('Selected: Approve Send mail')).toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith('Approve Send mail added before Send mail');
    const laid = autoLayout([steps[0], send]);
    expect(draftPosition('Send mail')).toBe(`${laid.get(5)?.x},${laid.get(5)?.y}`);
  });

  it('offers no approval before a read-only or write action', async () => {
    const write = step(5, 'Write file', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', tool: 'w', effect: 'write', arguments: {}, outputName: 'result' },
    });
    renderPage(<Host initial={[write]} selected={5} />);

    await userEvent.click(await screen.findByRole('button', { name: 'Run Write file after…' }));

    expect(screen.queryByRole('menuitem', { name: 'Add approval before' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas node search', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const canvas = () => screen.getByRole('region', { name: 'Workflow canvas' });
  const pane = () => flowPane(canvas());
  const search = () => screen.queryByRole('combobox', { name: 'Search nodes' });
  const settled = () => waitFor(() => expect(flowViewport(canvas())).not.toEqual({ x: 0, y: 0, zoom: 1 }));
  const openWithSlash = async () => {
    act(() => canvas().focus());
    await userEvent.keyboard('/');
  };
  const blockNode = (key: string, name: string, origin: Node['origin'] = 'project') =>
    buildNode({ id: `block:${key}`, name, category: 'Apps', origin });
  const near = (x: number, y: number) => ({ x: expect.closeTo(x, 0), y: expect.closeTo(y, 0) });
  const DROP = (key: string) => ({ types: [BLOCK_DRAG_TYPE], getData: () => key, dropEffect: '' });

  it('opens the search on a double-click on the pane and places the pick there', async () => {
    renderPage(<Host initial={[steps[0]]} />);
    await settled();
    const [x, y] = [600, 200];

    fireEvent.doubleClick(pane(), flowToScreen(canvas(), { x, y }));
    await userEvent.click(await screen.findByRole('option', { name: 'Approval' }));

    const added = screen.getByRole('group', { name: nodeName('Approval', 'Approval 2') });
    expect(draftPosition('Approval 2')).toBe(`${x},${y}`);
    await waitFor(() => expect(added).toHaveFocus());

    fireEvent.doubleClick(pane(), flowToScreen(canvas(), { x: x + 20, y: y + 20 }));
    await userEvent.click(await screen.findByRole('option', { name: 'Wait' }));

    expect(draftPosition('Wait 3')).toMatch(new RegExp(`^${x + 20},`));
    expect(draftPosition('Wait 3')).not.toBe(`${x + 20},${y + 20}`);
  });

  it('does not zoom on double-click', async () => {
    renderPage(<Host initial={[steps[0]]} />);
    await settled();
    const before = flowViewport(canvas());

    fireEvent.doubleClick(pane(), { clientX: 100, clientY: 80 });
    // React Flow's double-click zoom is a d3 transition of 250 ms on real timers, so only waiting past it shows it.
    await act(() => new Promise((resolve) => setTimeout(resolve, 300)));

    expect(flowViewport(canvas())).toEqual(before);
    await userEvent.keyboard('{Escape}');
  });

  it('opens nothing on a double-click on a node, an edge or the palette', async () => {
    renderPage(<Host initial={editable} />);

    fireEvent.doubleClick(screen.getByRole('group', { name: nodeName('Session', 'Extra') }));
    fireEvent.doubleClick(await screen.findByLabelText('Approve spec runs after Draft spec'));
    fireEvent.doubleClick(screen.getByRole('list', { name: 'Steps' }));

    expect(search()).not.toBeInTheDocument();
  });

  it('opens the search with / and with Space on the canvas region', async () => {
    renderPage(<Host initial={editable} selected={1} />);

    act(() => canvas().focus());
    await userEvent.keyboard(' ');
    expect(search()).toHaveFocus();
    await userEvent.keyboard('{Escape}');
    expect(search()).not.toBeInTheDocument();

    act(() => screen.getByRole('group', { name: nodeName('Wait', 'Cool off', 'Approve spec') }).focus());
    await userEvent.keyboard('/');
    expect(search()).toHaveValue('');
    await userEvent.click(screen.getByRole('option', { name: 'Approval' }));

    const added = await screen.findByRole('group', { name: nodeName('Approval', 'Approval 5', 'Draft spec') });
    await waitFor(() => expect(added).toHaveFocus());

    await userEvent.click(screen.getByRole('button', { name: 'Search nodes' }));
    expect(search()).toBeInTheDocument();
    await userEvent.keyboard('{Escape}');
  });

  it.each(['Control', 'Meta', 'Alt'])('leaves / and Space alone while %s is held', async (modifier) => {
    renderPage(<Host initial={editable} />);

    act(() => canvas().focus());
    await userEvent.keyboard(`{${modifier}>}/ {/${modifier}}`);

    expect(search()).not.toBeInTheDocument();
  });

  it('keeps Space for selecting a focused node', async () => {
    renderPage(<Host initial={editable} />);

    act(() => screen.getByRole('group', { name: nodeName('Session', 'Extra') }).focus());
    await userEvent.keyboard(' ');

    expect(screen.getByText('Selected: Extra')).toBeInTheDocument();
    expect(search()).not.toBeInTheDocument();
  });

  it('does not open the search while typing in a field', async () => {
    renderPage(<Host initial={editable} actionsEnabled blocksStatus="ready" />);

    await userEvent.type(screen.getByRole('textbox', { name: 'Search blocks' }), 'a/b c');

    expect(search()).not.toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Search blocks' })).toHaveValue('a/b c');
  });

  it('closes the search on a click outside it', async () => {
    renderPage(<Host initial={editable} />);

    await openWithSlash();
    await userEvent.click(screen.getByRole('button', { name: 'Elsewhere' }));

    expect(search()).not.toBeInTheDocument();
  });

  it('closes the search when the canvas turns read-only', async () => {
    const view = renderPage(<Host initial={editable} />);

    await openWithSlash();
    view.rerender(<Host initial={editable} readOnly />);
    expect(search()).not.toBeInTheDocument();

    view.rerender(<Host initial={editable} />);
    expect(search()).not.toBeInTheDocument();
  });

  it('adds a picked company block through install', async () => {
    const onInstallBlock = vi.fn();
    const entry = buildCompanyBlock({ label: 'Lookup' });
    const library: Blocks = {
      ...projectBlocks('ready', []),
      companyStatus: 'ready',
      company: [entry],
      wantSource: vi.fn(),
    };
    renderPage(
      <Host
        initial={steps}
        selected={2}
        actionsEnabled
        blocksStatus="ready"
        library={library}
        onInstallBlock={onInstallBlock}
      />,
    );

    await openWithSlash();
    await userEvent.click(screen.getByRole('option', { name: 'Lookup' }));

    expect(library.wantSource).toHaveBeenCalledWith('company');
    const [picked, insert] = onInstallBlock.mock.calls[0] as [CompanyBlock, (block: ModuleBlock) => void];
    expect(picked).toBe(entry);
    act(() => insert(buildBlock({ key: 'acme/lookup@1', label: 'Lookup' })));
    expect(
      await screen.findByRole('group', { name: nodeName('Action', 'Lookup', 'Approve spec') }),
    ).toBeInTheDocument();
  });

  it('inserts a company composite picked after a double-click at the pointer once it is installed', async () => {
    const onInstallBlock = vi.fn();
    const onInsertComposite = vi.fn();
    const flow = buildCompositeBlock();
    const library: Blocks = {
      ...projectBlocks('ready', []),
      companyStatus: 'ready',
      company: [buildCompanyBlock({ key: flow.key, label: 'Invoice flow', executor: 'composite' })],
      wantSource: vi.fn(),
    };
    renderPage(
      <Host
        initial={[steps[0]]}
        selected={1}
        actionsEnabled
        blocksStatus="ready"
        library={library}
        onInstallBlock={onInstallBlock}
        onInsertComposite={onInsertComposite}
      />,
    );
    await settled();

    fireEvent.doubleClick(pane(), flowToScreen(canvas(), { x: 600, y: 200 }));
    await userEvent.click(await screen.findByRole('option', { name: 'Invoice flow' }));
    const [, insert] = onInstallBlock.mock.calls[0] as [CompanyBlock, (block: ModuleBlock) => void];
    act(() => insert(flow));

    expect(onInsertComposite).toHaveBeenCalledWith(flow, near(600, 200), null);
  });

  it('inserts a project composite picked after a double-click at the pointer', async () => {
    const onInsertComposite = vi.fn();
    const flow = buildCompositeBlock();
    renderPage(
      <Host
        initial={[steps[0]]}
        selected={1}
        blocks={[flow]}
        dataNodes={[blockNode(flow.key, 'Invoice flow')]}
        actionsEnabled
        blocksStatus="ready"
        onInsertComposite={onInsertComposite}
      />,
    );
    await settled();

    fireEvent.doubleClick(pane(), flowToScreen(canvas(), { x: 600, y: 200 }));
    await userEvent.click(await screen.findByRole('option', { name: 'Invoice flow' }));

    expect(onInsertComposite).toHaveBeenCalledWith(flow, near(600, 200), null);
  });

  it('adds a picked project block as its palette entry does', async () => {
    const fetchBlock = buildBlock({ key: 'fetch@1', label: 'Fetch' });
    renderPage(
      <Host
        initial={steps}
        selected={1}
        blocks={[fetchBlock]}
        dataNodes={[blockNode('fetch@1', 'Fetch')]}
        actionsEnabled
        blocksStatus="ready"
      />,
    );

    await openWithSlash();
    await userEvent.click(screen.getByRole('option', { name: 'Fetch' }));

    expect(await screen.findByRole('group', { name: nodeName('Action', 'Fetch', 'Draft spec') })).toBeInTheDocument();
  });

  it('does not offer a block no step can be made from, and says so when one is dropped', async () => {
    const announce = vi.fn();
    const gate = buildBlock({ key: 'acme/gate@1', label: 'Gate', executor: 'control', target: null });
    renderPage(
      <Host
        initial={steps}
        blocks={[gate, buildBlock({ key: 'fetch@1', label: 'Fetch' })]}
        dataNodes={[blockNode('acme/gate@1', 'Gate'), blockNode('fetch@1', 'Fetch')]}
        actionsEnabled
        blocksStatus="ready"
        announce={announce}
      />,
    );

    await openWithSlash();
    expect(screen.getByRole('option', { name: 'Fetch' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Gate' })).not.toBeInTheDocument();
    await userEvent.keyboard('{Escape}');

    fireEvent.drop(canvas(), { dataTransfer: DROP('acme/gate@1'), clientX: 300, clientY: 200 });
    expect(announce).toHaveBeenCalledWith('Gate was not added: it cannot be added to a workflow');
  });

  it('inserts a picked built-in block from the Aixle list it asks for', async () => {
    const onInsertComposite = vi.fn();
    const aixle = buildAixleBlock();
    const library: Blocks = {
      ...projectBlocks('ready', []),
      aixleStatus: 'ready',
      aixle: [aixle],
      wantSource: vi.fn(),
    };
    renderPage(
      <Host
        initial={steps}
        selected={1}
        actionsEnabled
        blocksStatus="ready"
        library={library}
        dataNodes={[blockNode(aixle.key, aixle.label, 'builtin')]}
        onInsertComposite={onInsertComposite}
      />,
    );

    await openWithSlash();
    await userEvent.click(screen.getByRole('option', { name: aixle.label }));

    expect(library.wantSource).toHaveBeenCalledWith('aixle');
    expect(onInsertComposite).toHaveBeenCalledWith(
      expect.objectContaining({ key: aixle.key }),
      expect.objectContaining({ x: expect.any(Number) }),
      1,
    );
  });

  it.each([
    ['loading', 'Draft with an agent was not added: the block is still loading'],
    ['error', 'Draft with an agent was not added: the Aixle blocks could not be loaded'],
  ] as const)('says why a built-in block was not added while the Aixle list is %s', async (status, message) => {
    const announce = vi.fn();
    const onInsertComposite = vi.fn();
    const aixle = buildAixleBlock();
    renderPage(
      <Host
        initial={steps}
        actionsEnabled
        blocksStatus="ready"
        library={{ ...projectBlocks('ready', []), aixleStatus: status, wantSource: vi.fn() }}
        dataNodes={[blockNode(aixle.key, aixle.label, 'builtin')]}
        announce={announce}
        onInsertComposite={onInsertComposite}
      />,
    );

    await openWithSlash();
    await userEvent.click(screen.getByRole('option', { name: aixle.label }));

    expect(announce).toHaveBeenCalledWith(message);
    expect(onInsertComposite).not.toHaveBeenCalled();
  });

  it('does not open the search on a read-only canvas', async () => {
    renderPage(<Host initial={editable} readOnly />);

    act(() => canvas().focus());
    await userEvent.keyboard('/ ');
    fireEvent.doubleClick(pane(), { clientX: 100, clientY: 80 });

    expect(search()).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Search nodes' })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas typed ports', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const mcp = (key: string, ports: ModuleBlock['ports']): ModuleBlock => {
    const base = block(key, ports);
    return { ...base, target: base.target && { ...base.target, type: 'mcp_tool' } };
  };
  const fetcher = mcp('fetch', { in: {}, out: { rows: 'list<row>', note: 'string' } });
  const sender = mcp('send', { in: { row: 'row', loose: '' }, out: {} });
  const action = (id: number, name: string, key: string, patch: Partial<Step['kindConfig']> = {}) =>
    step(id, name, {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: key, arguments: {}, effect: 'read', ...patch },
    });
  const rowsFile = [{ name: 'rows.json', assetType: 'file' as const, required: true }];
  const pair = [{ ...action(1, 'Fetch rows', 'fetch'), outputAssetSpecs: rowsFile }, action(2, 'Send rows', 'send')];

  it('shows each port as text with its type, "any" when untyped', () => {
    renderPage(<Host initial={pair} blocks={[fetcher, sender]} />);

    const node = screen.getByRole('group', { name: /^Action Send rows/ });
    expect(within(node).getByRole('group', { name: 'Input row, type row' })).toHaveTextContent(/^row · row$/);
    expect(within(node).getByRole('group', { name: 'Input loose, type any' })).toHaveTextContent(/^loose · any$/);
    expect(
      within(screen.getByRole('group', { name: /^Action Fetch rows/ })).getByRole('group', {
        name: 'Output rows, type list<row>',
      }),
    ).toBeInTheDocument();
  });

  it('binds an argument through the Bind to menu: writes the token, adds the dependency, announces', async () => {
    const announce = vi.fn();
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={pair} blocks={[fetcher, sender]} selected={2} announce={announce} onStepsChange={onStepsChange} />,
    );

    await userEvent.click(screen.getByRole('button', { name: 'Bind row of Send rows to…' }));
    const menu = await screen.findByRole('menu');
    // No type filtering: a list<row> port is offered for a row argument.
    expect(
      within(menu)
        .getAllByRole('menuitem')
        .map((item) => item.textContent),
    ).toEqual(['Fetch rows: rows (list<row>)', 'New node from this port…']);
    await userEvent.click(within(menu).getByRole('menuitem', { name: 'Fetch rows: rows (list<row>)' }));

    const next = onStepsChange.mock.calls[0][0](pair) as Step[];
    expect(next.find((s) => s.id === 2)?.kindConfig.arguments).toEqual({ row: '{{output:1:rows.json}}' });
    expect(next.find((s) => s.id === 2)?.dependsOnStepIds).toEqual([1]);
    expect(await screen.findByLabelText('Fetch rows feeds Send rows')).toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith('Send rows now reads row from Fetch rows: rows');
  });

  it('offers no step that would loop back, and removes a binding without dropping the dependency', async () => {
    const bound = [
      pair[0],
      {
        ...pair[1],
        dependsOnStepIds: [1],
        kindConfig: { ...pair[1].kindConfig, arguments: { row: '{{output:1:rows.json}}' } },
      },
    ];
    const onStepsChange = vi.fn();
    renderPage(<Host initial={bound} blocks={[fetcher, sender]} selected={2} onStepsChange={onStepsChange} />);

    expect(screen.getByRole('group', { name: 'Input row, type row, bound' })).toHaveTextContent(
      /^row · row \(bound\)$/,
    );
    await userEvent.click(screen.getByRole('button', { name: 'Bind row of Send rows to…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Remove binding' }));

    const next = onStepsChange.mock.calls[0][0](bound) as Step[];
    expect(next.find((s) => s.id === 2)?.kindConfig.arguments).toEqual({});
    expect(next.find((s) => s.id === 2)?.dependsOnStepIds).toEqual([1]);
  });

  it('offers no source when every earlier step would loop back', async () => {
    const onStepsChange = vi.fn();
    const looped = [{ ...pair[0], dependsOnStepIds: [2] }, pair[1]];
    renderPage(<Host initial={looped} blocks={[fetcher, sender]} selected={2} onStepsChange={onStepsChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'Bind row of Send rows to…' }));

    expect(await screen.findByText('No earlier step has an output port')).toBeInTheDocument();
    expect(screen.getAllByRole('menuitem').map((item) => item.textContent)).toEqual(['New node from this port…']);
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('refuses a twenty-first output token with a notification, once, and leaves the draft alone', async () => {
    const announce = vi.fn();
    const onStepsChange = vi.fn();
    const crowded = {
      ...pair[1],
      kindConfig: {
        ...pair[1].kindConfig,
        arguments: { many: Array.from({ length: 20 }, (_, i) => ({ v: `{{output:1:p${i}.json}}` })) },
      },
    };
    renderPage(
      <Host
        initial={[pair[0], crowded]}
        blocks={[fetcher, sender]}
        selected={2}
        announce={announce}
        onStepsChange={onStepsChange}
      />,
    );

    await userEvent.click(screen.getByRole('button', { name: 'Bind row of Send rows to…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Fetch rows: rows (list<row>)' }));

    expect(
      await screen.findByText('Send rows already reads 20 step outputs, the most one action can'),
    ).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
    expect(announce).not.toHaveBeenCalled();
  });

  it('offers no binding on a Wrapper target, which cannot read step outputs', () => {
    const wrapper = action(2, 'Send rows', 'send', { target: 'wrapper' });
    renderPage(<Host initial={[pair[0], wrapper]} blocks={[fetcher, sender]} selected={2} />);

    expect(screen.queryByRole('button', { name: /^Bind / })).not.toBeInTheDocument();
  });

  it('offers no binding while read-only', () => {
    renderPage(<Host initial={pair} blocks={[fetcher, sender]} selected={2} readOnly />);

    expect(screen.queryByRole('button', { name: /^Bind / })).not.toBeInTheDocument();
  });

  it('keeps the mismatch label over the colour', async () => {
    const typedFetcher = mcp('fetch', { in: {}, out: { rows: 'aixle/record@1' } });
    const bound = [
      pair[0],
      {
        ...pair[1],
        dependsOnStepIds: [1],
        kindConfig: { ...pair[1].kindConfig, arguments: { row: '{{output:1:rows.json}}' } },
      },
    ];
    const issue: WorkflowIssue = {
      severity: 'error',
      code: 'type_mismatch',
      stepKey: '2',
      field: 'arguments.row',
      message: 'row expects row but rows is a record.',
    };
    renderPage(<Host initial={bound} blocks={[typedFetcher, sender]} issues={[issue]} />);

    expect(await screen.findByText('Type mismatch')).toBeInTheDocument();
    expect(screen.getByTestId('handle:1:out:rows')).toHaveAttribute('data-family', 'record');
  });

  it('labels a mismatched edge with text and marks the chip invalid, from the server issue', async () => {
    const bound = [
      pair[0],
      {
        ...pair[1],
        dependsOnStepIds: [1],
        kindConfig: { ...pair[1].kindConfig, arguments: { row: '{{output:1:rows.json}}' } },
      },
    ];
    const issue: WorkflowIssue = {
      severity: 'error',
      code: 'type_mismatch',
      stepKey: '2',
      field: 'arguments.row',
      message: 'row expects row but rows is list<row>. Use a For each step.',
    };
    renderPage(<Host initial={bound} blocks={[fetcher, sender]} issues={[issue]} />);

    expect(await screen.findByText('Type mismatch')).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Input row, type row, bound, type mismatch' })).toHaveTextContent(
      '(mismatch)',
    );
    expect(screen.getByRole('group', { name: 'Input loose, type any' })).toBeInTheDocument();
  });

  it('lists a node’s problems in a popover, errors first, and applies a fix from it', async () => {
    const issues: WorkflowIssue[] = [
      { severity: 'warning', code: 'w', stepKey: '3', field: 'instructions', message: 'Maybe slow.' },
      {
        severity: 'error',
        code: 'not_upstream',
        stepKey: '3',
        field: 'instructions',
        message: 'Draft spec is not upstream.',
        fix: { kind: 'add_dependency', stepKey: '1' },
      },
    ];
    const lone = [steps[0], step(3, 'Cool off', { kind: 'wait', kindConfig: { delaySeconds: 60 } })];
    renderPage(
      <Host initial={lone} issues={issues} fixLabel={(fix: IssueFix) => `Run after Draft spec (${fix.kind})`} />,
    );

    const badge = screen.getByRole('button', { name: /1 error.*1 warning/ });
    await userEvent.click(badge);
    const list = await screen.findByRole('list', { name: 'Problems with Cool off' });
    const items = within(list).getAllByRole('listitem');
    expect(items[0]).toHaveTextContent('Draft spec is not upstream.');
    expect(within(items[0]).getByLabelText('Error')).toBeInTheDocument();
    expect(items[1]).toHaveTextContent('Maybe slow.');
    expect(within(items[1]).getByLabelText('Warning')).toBeInTheDocument();

    await userEvent.click(within(items[0]).getByRole('button', { name: 'Run after Draft spec (add_dependency)' }));

    expect(await screen.findByRole('group', { name: /^Wait Cool off, runs after Draft spec/ })).toBeInTheDocument();
  });

  it('keeps Delete inside the problems popover from removing the selected step', async () => {
    const onRequestDelete = vi.fn();
    const issues: WorkflowIssue[] = [
      { severity: 'error', code: 'x', stepKey: '1', field: 'instructions', message: 'Broken.' },
    ];
    renderPage(<Host initial={steps} issues={issues} selected={1} onRequestDelete={onRequestDelete} />);

    await userEvent.click(screen.getByRole('button', { name: /1 error/ }));
    await screen.findByRole('list', { name: 'Problems with Draft spec' });
    await userEvent.keyboard('{Delete}{Backspace}');

    expect(onRequestDelete).not.toHaveBeenCalled();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas composite blocks', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const INSTANCE = '11111111-1111-4111-8111-111111111111';
  const flow = buildCompositeBlock();
  const rowsFile = [{ name: 'rows.json', assetType: 'file' as const, required: true }];
  const inner = (id: number, name: string, node: string, patch: Partial<Step> = {}) =>
    step(id, name, { composite: { ref: flow.key, instance: INSTANCE, node }, ...patch });
  const grouped = () => [
    step(1, 'Fetch rows', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: 'fetch', arguments: {}, effect: 'read' },
      outputAssetSpecs: rowsFile,
    }),
    inner(2, 'Summarise', 'summarise', { dependsOnStepIds: [1], budgetCents: 40 }),
    inner(3, 'Send invoice', 'send_invoice', {
      kind: 'action',
      kindConfig: { target: 'rest_operation', arguments: { body: '' }, effect: 'send' },
      budgetCents: 25,
      dependsOnStepIds: [2],
    }),
    step(4, 'After', { dependsOnStepIds: [3] }),
  ];
  const blocks = [fetchBlock, flow];
  const collapsed = 'Group Invoice flow, 2 steps, 0 problems, collapsed';

  it('draws an instance as one collapsed node with its ports, caps and no inner step', async () => {
    renderPage(<Host initial={grouped()} blocks={blocks} />);

    const node = screen.getByRole('group', { name: collapsed });
    expect(node).toHaveTextContent('Invoice flow');
    expect(node).toHaveTextContent('caps up to $0.65');
    expect(within(node).getByRole('group', { name: 'Input invoice, type string, not connected' })).toHaveTextContent(
      'not connected',
    );
    expect(within(node).getByRole('group', { name: 'Output sent, type string' })).toHaveTextContent(/^sent · string$/);
    expect(screen.getByTestId(`handle:${INSTANCE}:out:sent`)).toHaveAttribute('data-family', 'any');
    expect(screen.getByTestId(`handle:${INSTANCE}:out:sent`)).toHaveAttribute('data-shape', 'hollow');
    expect(screen.queryByRole('group', { name: /Summarise/ })).not.toBeInTheDocument();
    expect(await screen.findByLabelText('Invoice flow runs after Fetch rows')).toBeInTheDocument();
  });

  it('marks a legacy instance as fixed when inserted and names its ports', () => {
    renderPage(<Host initial={grouped()} blocks={blocks} />);

    const node = screen.getByRole('group', { name: collapsed });
    expect(node).toHaveTextContent('Inputs fixed when inserted');
    expect(within(node).getByRole('group', { name: 'Input invoice, type string, not connected' })).toBeVisible();
    expect(within(node).getByRole('group', { name: 'Output sent, type string' })).toBeVisible();
  });

  it('marks a legacy group', async () => {
    renderPage(<Host initial={grouped()} blocks={blocks} />);

    const chip = within(screen.getByRole('group', { name: collapsed })).getByRole('group', {
      name: "Inputs of Invoice flow were fixed when it was inserted and can't be reconnected",
    });
    expect(chip).toHaveTextContent('Inputs fixed when inserted');

    await userEvent.hover(chip);
    expect(await screen.findByRole('tooltip')).toHaveTextContent(/pasted in when the block was inserted/);
  });

  it('does not mark a group that stores its bindings', () => {
    const steps = grouped().map((s) => (s.composite ? { ...s, portBindings: {} } : s));
    renderPage(<Host initial={steps} blocks={blocks} />);

    expect(screen.queryByRole('group', { name: /were fixed when it was inserted/ })).not.toBeInTheDocument();
  });

  it('names the ports of a stored instance on the collapsed node and on the expanded frame', async () => {
    const stored = { invoice: { literal: 'INV-1' } };
    const steps = grouped().map((s) => (s.composite ? { ...s, portBindings: stored } : s));
    renderPage(<Host initial={steps} blocks={blocks} />);

    const node = screen.getByRole('group', { name: collapsed });
    expect(node).not.toHaveTextContent('Inputs fixed when inserted');
    expect(within(node).getByRole('group', { name: 'Input invoice, type string' })).toBeVisible();
    expect(within(node).getByRole('group', { name: 'Output sent, type string' })).toBeVisible();

    await userEvent.click(within(node).getByRole('button', { name: 'Expand Invoice flow' }));
    const frame = await screen.findByRole('group', { name: 'Group Invoice flow, 2 steps, 0 problems, expanded' });
    expect(within(frame).getByRole('group', { name: 'Input invoice, type string' })).toBeVisible();
    expect(within(frame).getByRole('group', { name: 'Output sent, type string' })).toBeVisible();
  });

  it('draws a bound port as an edge into the group, and none for a context value while there is no start node', async () => {
    const withBinding = (binding: NonNullable<Step['portBindings']>[string]) =>
      grouped().map((s) => (s.composite ? { ...s, portBindings: { invoice: binding } } : s));
    const failures = vi.spyOn(console, 'error').mockImplementation(() => {});

    const view = renderPage(
      <Host
        initial={withBinding({ output: { step: 1, file: 'rows.json' }, creates_dependency: true })}
        blocks={blocks}
      />,
    );
    expect(await screen.findByLabelText('Fetch rows feeds invoice of Invoice flow')).toBeInTheDocument();
    view.unmount();

    renderPage(<Host initial={withBinding({ context: 'fired_at' })} blocks={blocks} />);
    expect(await screen.findByRole('group', { name: collapsed })).toBeInTheDocument();
    expect(screen.queryByLabelText(/feeds invoice of Invoice flow/)).not.toBeInTheDocument();
    expect(failures).not.toHaveBeenCalled();
    failures.mockRestore();
  });

  it('says when a newer version of the block is available', () => {
    renderPage(<Host initial={grouped()} blocks={[...blocks, buildCompositeBlock({ key: 'local/invoice-flow@2' })]} />);

    expect(screen.getByRole('group', { name: collapsed })).toHaveTextContent('v2 available');
  });

  it('gathers the problems of the inner steps on the node and lists each under its step', async () => {
    renderPage(
      <Host
        initial={grouped()}
        blocks={blocks}
        issues={[
          {
            severity: 'error',
            code: 'missing_input',
            stepKey: '2',
            field: 'instructions',
            message: 'No output named plan.',
          },
          { severity: 'warning', code: 'unused', stepKey: '3', field: 'instructions', message: 'Nothing reads this.' },
        ]}
      />,
    );

    const node = screen.getByRole('group', { name: 'Group Invoice flow, 2 steps, 2 problems, collapsed' });
    await userEvent.click(within(node).getByRole('button', { name: /1 error/ }));

    const list = await screen.findByRole('list', { name: 'Problems with Summarise' });
    expect(list).toHaveTextContent('No output named plan.');
    expect(screen.getByRole('list', { name: 'Problems with Send invoice' })).toHaveTextContent('Nothing reads this.');
  });

  it('expands to the inner steps in a frame and collapses again, announcing and keeping focus', async () => {
    const announce = vi.fn();
    renderPage(<Host initial={grouped()} blocks={blocks} announce={announce} />);

    await userEvent.click(screen.getByRole('button', { name: 'Expand Invoice flow' }));

    expect(
      await screen.findByRole('group', { name: nodeName('Session', 'Summarise', 'Fetch rows') }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole('group', { name: 'Group Invoice flow, 2 steps, 0 problems, expanded' }),
    ).toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith('Invoice flow expanded');
    await waitFor(() =>
      expect(screen.getByRole('group', { name: 'Group Invoice flow, 2 steps, 0 problems, expanded' })).toHaveFocus(),
    );

    await userEvent.click(screen.getByRole('button', { name: 'Collapse Invoice flow' }));

    expect(await screen.findByRole('group', { name: collapsed })).toBeInTheDocument();
    expect(screen.queryByRole('group', { name: /Summarise/ })).not.toBeInTheDocument();
  });

  it('ungroups: the steps stay, only their provenance goes', async () => {
    const onStepsChange = vi.fn();
    renderPage(<Host initial={grouped()} blocks={blocks} onStepsChange={onStepsChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'Ungroup Invoice flow' }));

    const next = onStepsChange.mock.calls[0][0](grouped()) as Step[];
    expect(next.map((s) => s.composite)).toEqual([null, null, null, null]);
    expect(next.map((s) => s.name)).toEqual(['Fetch rows', 'Summarise', 'Send invoice', 'After']);
    expect(await screen.findByRole('group', { name: /^Session Summarise/ })).toBeInTheDocument();
    expect(screen.queryByRole('group', { name: /^Group / })).not.toBeInTheDocument();
  });

  it('binds an in port: writes the argument the block names, adds the dependency and says so', async () => {
    const announce = vi.fn();
    const onStepsChange = vi.fn();
    renderPage(<Host initial={grouped()} blocks={blocks} announce={announce} onStepsChange={onStepsChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'Bind invoice of Invoice flow to…' }));
    const menu = await screen.findByRole('menu');
    await userEvent.click(within(menu).getByRole('menuitem', { name: 'Fetch rows: rows (list<row>)' }));

    const next = onStepsChange.mock.calls[0][0](grouped()) as Step[];
    const sender = next.find((s) => s.id === 3);
    expect(sender?.kindConfig.arguments).toEqual({ body: '{{output:1:rows.json}}' });
    expect(sender?.dependsOnStepIds).toEqual([2, 1]);
    expect(announce).toHaveBeenCalledWith('Invoice flow now reads invoice from Fetch rows: rows');
    expect(await screen.findByRole('group', { name: 'Input invoice, type string' })).toBeInTheDocument();
  });

  it('offers neither Ungroup nor Bind while read-only, and still shows the group', () => {
    renderPage(<Host initial={grouped()} blocks={blocks} readOnly />);

    expect(screen.getByRole('group', { name: collapsed })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Expand Invoice flow' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Ungroup Invoice flow' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^Bind / })).not.toBeInTheDocument();
  });

  it('never deletes a group with the Delete key', async () => {
    const onRequestDelete = vi.fn();
    renderPage(<Host initial={grouped()} blocks={blocks} onRequestDelete={onRequestDelete} />);

    screen.getByRole('group', { name: collapsed }).focus();
    await userEvent.keyboard('{Delete}');

    expect(onRequestDelete).not.toHaveBeenCalled();
  });

  it('moves every step of a group with the group, from the keyboard', async () => {
    renderPage(<Host initial={grouped()} blocks={blocks} />);
    const before = [draftPosition('Summarise'), draftPosition('Send invoice')];

    const user = userEvent.setup();
    screen.getByRole('group', { name: collapsed }).focus();
    await user.keyboard('{Enter}');
    await user.keyboard('{ArrowRight>}');
    await user.keyboard('{/ArrowRight}');

    const shifted = (position: string | undefined) => Number(position?.split(',')[0]);
    await waitFor(() => expect(draftPosition('Summarise')).not.toBe('auto'));
    expect(before).toEqual(['auto', 'auto']);
    expect(shifted(draftPosition('Send invoice')) - shifted(draftPosition('Summarise'))).toBeGreaterThan(0);
  });

  it('rolls up a collapsed group as its worst state with a count', async () => {
    const store = createOverlayStore();
    const runOf = (states: Record<number, OverlayStepRun['state']>) =>
      buildOverlay({
        runId: 7,
        live: true,
        stepRuns: Object.entries(states).map(([id, state]) => stepRunOf(Number(id), state)),
        assets: [],
        drawnStepIds: new Set([1, 2, 3, 4]),
        stale: false,
      });
    store.set(runOf({ 1: 'completed', 2: 'completed', 3: 'running' }));
    renderPage(<Host initial={grouped()} blocks={blocks} overlayStore={store} />);

    const node = screen.getByRole('group', { name: collapsed });
    expect(within(node).getByRole('group', { name: 'Run state of Invoice flow' })).toHaveTextContent(
      /^Running · 1 of 2 steps done$/,
    );
    expect(node).toHaveAccessibleDescription(/^Running, 1 of 2 steps done\./);

    act(() => store.set(runOf({ 1: 'completed', 2: 'running', 3: 'failed' })));
    expect(within(node).getByRole('group', { name: 'Run state of Invoice flow' })).toHaveTextContent(
      /^Failed · 0 of 2 steps done$/,
    );

    act(() => store.set(runOf({ 1: 'completed', 2: 'skipped', 3: 'completed' })));
    expect(within(node).getByRole('group', { name: 'Run state of Invoice flow' })).toHaveTextContent(
      /^Skipped · 2 of 2 steps done$/,
    );

    await userEvent.click(within(node).getByRole('button', { name: 'Expand Invoice flow' }));
    expect(screen.queryByRole('group', { name: 'Run state of Invoice flow' })).not.toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Run state of Summarise' })).toHaveTextContent(/^Skipped$/);
  });
});

const stepRunOf = (stepId: number, state: OverlayStepRun['state'], patch: Partial<OverlayStepRun> = {}) => ({
  id: stepId,
  stepId,
  stepName: `Step ${stepId}`,
  state,
  errorMessage: null,
  awaitedReviewers: [],
  startedAt: null,
  completedAt: null,
  ...patch,
});

describe('Projects/Workflows/canvas/WorkflowCanvas run overlay', () => {
  const runOf = (runId: number, stepRuns: OverlayStepRun[]) =>
    buildOverlay({ runId, live: true, stepRuns, assets: [], drawnStepIds: new Set([1, 2, 3]), stale: false });

  it('announces a state change once', async () => {
    const announce = vi.fn();
    const store = createOverlayStore();
    store.set(runOf(7, [stepRunOf(1, 'pending')]));
    renderPage(<Host initial={steps} overlayStore={store} announce={announce} />);

    await act(async () => store.set(runOf(7, [stepRunOf(1, 'running')])));
    await act(async () => store.set(runOf(7, [stepRunOf(1, 'running', { startedAt: '2026-12-04T09:00:00Z' })])));
    await act(async () => store.set(runOf(7, [stepRunOf(1, 'completed'), stepRunOf(2, 'waiting_input')])));
    await act(async () => store.set(runOf(8, [stepRunOf(1, 'failed')])));
    await act(async () => store.set(runOf(8, [stepRunOf(1, 'failed', { completedAt: '2026-12-04T09:05:00Z' })])));

    expect(announce.mock.calls).toEqual([['Draft spec: Running'], ['Draft spec: Completed. Approve spec: Waiting']]);
    expect(screen.getByRole('group', { name: 'Run state of Draft spec' })).toHaveTextContent(/^Failed$/);
  });

  it('announces the first state change of a run whose steps start as the last run left them', async () => {
    const announce = vi.fn();
    const store = createOverlayStore();
    store.set(runOf(7, [stepRunOf(1, 'pending')]));
    renderPage(<Host initial={steps} overlayStore={store} announce={announce} />);

    await act(async () => store.set(runOf(8, [stepRunOf(1, 'pending')])));
    await act(async () => store.set(runOf(8, [stepRunOf(1, 'running')])));

    expect(announce.mock.calls).toEqual([['Draft spec: Running']]);
  });

  it('announces the first state change of a run shown after none', async () => {
    const announce = vi.fn();
    const store = createOverlayStore();
    renderPage(<Host initial={steps} overlayStore={store} announce={announce} />);

    await act(async () => store.set(runOf(8, [])));
    await act(async () => store.set(runOf(8, [stepRunOf(1, 'running')])));

    expect(announce.mock.calls).toEqual([['Draft spec: Running']]);
  });

  it('draws the stale banner the host gives above the canvas', () => {
    renderPage(
      <Host
        initial={steps}
        overlayStore={createOverlayStore()}
        staleBanner={<p>This run used an earlier version</p>}
      />,
    );

    expect(screen.getByText('This run used an earlier version')).toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas a step inside a collapsed group', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const INSTANCE = '11111111-1111-4111-8111-111111111111';
  const flow = buildCompositeBlock();
  const inner = (id: number, name: string, node: string, patch: Partial<Step> = {}) =>
    step(id, name, { composite: { ref: flow.key, instance: INSTANCE, node }, ...patch });
  const grouped = () => [
    step(1, 'Fetch rows'),
    inner(2, 'Summarise', 'summarise', { dependsOnStepIds: [1] }),
    inner(3, 'Send invoice', 'send_invoice', { dependsOnStepIds: [2] }),
  ];
  const palette = () => screen.getByRole('list', { name: 'Steps' });

  it('opens the group that holds the selected step, so the step is on the canvas', async () => {
    renderPage(<Host initial={grouped()} blocks={[flow]} selected={2} />);

    expect(await screen.findByRole('group', { name: /^Session Summarise/ })).toBeInTheDocument();
    expect(
      screen.getByRole('group', { name: 'Group Invoice flow, 2 steps, 0 problems, expanded' }),
    ).toBeInTheDocument();
  });

  it('lets the person collapse that group again without opening it a second time', async () => {
    renderPage(<Host initial={grouped()} blocks={[flow]} selected={2} />);

    await userEvent.click(await screen.findByRole('button', { name: 'Collapse Invoice flow' }));

    expect(await screen.findByRole('group', { name: /collapsed/ })).toBeInTheDocument();
  });

  it('adds from the palette after the selected inner step and focuses the new node', async () => {
    renderPage(<Host initial={grouped()} blocks={[flow]} selected={2} />);

    await userEvent.click(within(palette()).getByRole('button', { name: 'Approval' }));

    const added = await screen.findByRole('group', { name: /^Approval Approval 4, runs after Summarise/ });
    await waitFor(() => expect(added).toHaveFocus());
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas Save as block', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const plain = [
    step(1, 'Fetch'),
    step(2, 'Summarise', { dependsOnStepIds: [1] }),
    step(3, 'Send', { dependsOnStepIds: [2] }),
  ];

  function show(props: { onSelect?: (id: number | null) => void; dirty?: boolean; readOnly?: boolean } = {}) {
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={plain}
          issues={[]}
          blocks={[]}
          actionsEnabled
          selection={null}
          readOnly={props.readOnly ?? false}
          onSelect={props.onSelect ?? vi.fn()}
          onStepsChange={vi.fn()}
          projectId={7}
          workflowId={3}
          dirty={props.dirty ?? false}
        />
      </div>,
    );
  }

  it('picks steps with Shift+click without opening them, and opens the dialog with them checked', async () => {
    const onSelect = vi.fn();
    show({ onSelect });

    fireEvent.click(screen.getByRole('group', { name: nodeName('Session', 'Fetch') }), { shiftKey: true });
    fireEvent.click(screen.getByRole('group', { name: nodeName('Session', 'Send', 'Summarise') }), { shiftKey: true });

    expect(onSelect).not.toHaveBeenCalled();
    expect(screen.getByText('2 steps picked')).toBeInTheDocument();
    expect(screen.getByRole('group', { name: /^Session Fetch.*picked for Save as block/ })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Save as block' }));

    const dialog = await screen.findByRole('dialog', { name: 'Save as block' });
    expect(within(dialog).getByRole('checkbox', { name: 'Fetch' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'Summarise' })).not.toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'Send' })).toBeChecked();
  });

  it('lets a person who cannot use the mouse open the dialog with nothing picked, and pick there', async () => {
    show();

    await userEvent.click(screen.getByRole('button', { name: 'Save as block' }));

    const dialog = await screen.findByRole('dialog', { name: 'Save as block' });
    expect(within(dialog).getAllByRole('checkbox')).toHaveLength(3);
    expect(
      within(dialog)
        .getAllByRole('checkbox')
        .some((box) => (box as HTMLInputElement).checked),
    ).toBe(false);
  });

  it('is not offered while read-only', () => {
    show({ readOnly: true });

    expect(screen.queryByRole('button', { name: 'Save as block' })).not.toBeInTheDocument();
  });

  it('a plain click still opens the step and lets go of the picks', async () => {
    const onSelect = vi.fn();
    show({ onSelect });
    fireEvent.click(screen.getByRole('group', { name: nodeName('Session', 'Fetch') }), { shiftKey: true });

    fireEvent.click(screen.getByRole('group', { name: /^Session Summarise/ }));

    expect(onSelect).toHaveBeenCalledWith(2);
    expect(screen.queryByText('1 step picked')).not.toBeInTheDocument();
  });
  it('does not let a Shift+click leave the keyboard unable to select', async () => {
    const onSelect = vi.fn();
    show({ onSelect });
    fireEvent.click(screen.getByRole('group', { name: nodeName('Session', 'Fetch') }), { shiftKey: true });

    screen.getByRole('group', { name: /^Session Summarise/ }).focus();
    await userEvent.keyboard('{Enter}');

    expect(onSelect).toHaveBeenCalledWith(2);
  });

  it('does not count a step that is not saved yet among the steps picked', () => {
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={[step(1, 'Fetch'), step(-1, 'Brand new', { position: 2 })]}
          issues={[]}
          blocks={[]}
          actionsEnabled
          selection={null}
          readOnly={false}
          onSelect={vi.fn()}
          onStepsChange={vi.fn()}
          projectId={7}
          workflowId={3}
        />
      </div>,
    );

    fireEvent.click(screen.getByRole('group', { name: /^Session Brand new/ }), { shiftKey: true });
    fireEvent.click(screen.getByRole('group', { name: nodeName('Session', 'Fetch') }), { shiftKey: true });

    expect(screen.getByText('1 step picked')).toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas inserting a composite from the palette', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  it('tells the builder which step is selected, so the block runs after it', async () => {
    const onInsertComposite = vi.fn();
    const flow = buildCompositeBlock();
    renderPage(
      <Host
        initial={steps}
        blocks={[flow]}
        selected={2}
        actionsEnabled
        blocksStatus="ready"
        onInsertComposite={onInsertComposite}
      />,
    );

    await userEvent.click(screen.getByRole('button', { name: /Invoice flow/ }));

    expect(onInsertComposite).toHaveBeenCalledWith(flow, expect.objectContaining({ x: expect.any(Number) }), 2);
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas installing a company block from the palette', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  it('adds the installed block after the step that was selected when it was picked', async () => {
    const onInstallBlock = vi.fn();
    const onInsertComposite = vi.fn();
    const entry = buildCompanyBlock({ label: 'Lookup' });
    const library: Blocks = {
      status: 'ready',
      blocks: [],
      aixleStatus: 'ready',
      aixle: [],
      companyStatus: 'ready',
      company: [entry],
      companyTruncated: false,
      wantSource: vi.fn(),
    };
    const flow = buildCompositeBlock();
    renderPage(
      <Host
        initial={steps}
        selected={2}
        actionsEnabled
        blocksStatus="ready"
        library={library}
        onInstallBlock={onInstallBlock}
        onInsertComposite={onInsertComposite}
      />,
    );

    await userEvent.click(screen.getByRole('tab', { name: 'Your company' }));
    await userEvent.click(screen.getByRole('button', { name: 'Install and add Lookup' }));
    await userEvent.click(screen.getByRole('button', { name: 'Select Draft spec' }));
    expect(onInsertComposite).not.toHaveBeenCalled();
    const [picked, insert] = onInstallBlock.mock.calls[0] as [CompanyBlock, (block: ModuleBlock) => void];
    act(() => insert(flow));

    expect(picked).toBe(entry);
    expect(onInsertComposite).toHaveBeenCalledWith(flow, expect.objectContaining({ x: expect.any(Number) }), 2);
  });

  it('inserts nothing and says so when the step it was to follow is gone by the time the install is ready', async () => {
    const onInstallBlock = vi.fn();
    const onInsertComposite = vi.fn();
    const announce = vi.fn();
    const entry = buildCompanyBlock({ label: 'Lookup' });
    const library: Blocks = {
      status: 'ready',
      blocks: [],
      aixleStatus: 'ready',
      aixle: [],
      companyStatus: 'ready',
      company: [entry],
      companyTruncated: false,
      wantSource: vi.fn(),
    };
    renderPage(
      <Host
        initial={steps}
        selected={2}
        actionsEnabled
        blocksStatus="ready"
        library={library}
        announce={announce}
        onInstallBlock={onInstallBlock}
        onInsertComposite={onInsertComposite}
      />,
    );

    await userEvent.click(screen.getByRole('tab', { name: 'Your company' }));
    await userEvent.click(screen.getByRole('button', { name: 'Install and add Lookup' }));
    await userEvent.click(screen.getByRole('button', { name: 'Remove second' }));
    const [, insert] = onInstallBlock.mock.calls[0] as [CompanyBlock, (block: ModuleBlock) => void];
    act(() => insert(buildCompositeBlock()));

    expect(onInsertComposite).not.toHaveBeenCalled();
    expect(announce).toHaveBeenCalledWith(expect.stringMatching(/no longer there/));
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas connecting block ports', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
    // The toast queue outlives a test and shows five at a time, so refusals of earlier tests would hide this one's.
    notifications.clean();
  });
  afterEach(() => {
    restoreResizeObserver();
    vi.restoreAllMocks();
  });

  const A = '11111111-1111-4111-8111-111111111111';
  const B = '22222222-2222-4222-8222-222222222222';
  const flow = buildCompositeBlock();
  const blocks = [fetchBlock, flow];
  const ROUTE = 'POST /api/v1/projects/1/blocks/port_check';
  const fits = { ok: true, reason: null, note: null };
  const REASON = 'This input takes a text, but the output is a list of rows.';
  const answers = (verdict: { ok: boolean; reason: string | null; note: string | null }) =>
    answerFetch({
      [ROUTE]: (init?: RequestInit) => ({
        verdicts: (JSON.parse(String(init?.body)).pairs as unknown[]).map(() => verdict),
      }),
    });

  const member = (instance: string, id: number, node: string, patch: Partial<Step> = {}) =>
    step(id, node === 'summarise' ? `Summarise ${instance[0]}` : `Send ${instance[0]}`, {
      composite: { ref: flow.key, instance, node },
      portBindings: {},
      ...patch,
    });
  const fetchRows = () =>
    step(1, 'Fetch rows', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: 'fetch', arguments: {}, effect: 'read' },
      outputAssetSpecs: [{ name: 'rows.json', assetType: 'file' as const, required: true }],
    });
  const twoGroups = () => [
    fetchRows(),
    member(A, 2, 'summarise'),
    member(A, 3, 'send_invoice', { dependsOnStepIds: [2] }),
    member(B, 4, 'summarise'),
    member(B, 5, 'send_invoice', { dependsOnStepIds: [4] }),
  ];
  const mapsOf = (steps: Step[], instance: string) =>
    steps.filter((s) => s.composite?.instance === instance).map((s) => s.portBindings);

  async function drag(from: string, to: string) {
    const target = await screen.findByTestId(to);
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => target });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [target] });
    fireEvent.mouseDown(await screen.findByTestId(from), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, { clientX: 50, clientY: 50 });
    fireEvent.mouseUp(document, { clientX: 50, clientY: 50 });
  }
  const updated = (spy: ReturnType<typeof vi.fn>, from: Step[]) => spy.mock.calls[0][0](from) as Step[];

  it('connects a group out port to another group in port when the server allows it', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={twoGroups()}
        blocks={blocks}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    await drag(`handle:${A}:out:sent`, `handle:${B}:in:invoice`);

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const next = updated(onStepsChange, twoGroups());
    const entry = { invoice: { output: { step: 3, file: 'sent.json' }, creates_dependency: true } };
    expect(mapsOf(next, B)).toEqual([entry, entry]);
    expect(next.find((s) => s.id === 5)?.dependsOnStepIds).toEqual([4, 3]);
    expect(announce).toHaveBeenCalledWith('Invoice flow now reads invoice from Send 1: sent.');
    expect(await screen.findByLabelText('Invoice flow feeds invoice of Invoice flow')).toBeInTheDocument();
  });

  it('connects an action step out port to a group in port through the same server check', async () => {
    const fetchSpy = answers(fits);
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );

    await drag('handle:1:out:rows', `handle:${B}:in:invoice`);

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const next = updated(onStepsChange, twoGroups());
    expect(mapsOf(next, B)[0]).toEqual({
      invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true },
    });
    expect(fetchSpy).toHaveBeenCalled();
  });

  it('writes an action step argument for an action step in port, by the same drag', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const send = step(5, 'Send row', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: 'send', arguments: {}, effect: 'send' },
    });
    renderPage(
      <Host
        initial={[fetchRows(), send]}
        blocks={[fetchBlock, sendBlock]}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
      />,
    );

    await drag('handle:1:out:rows', 'handle:5:in:row');

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const next = updated(onStepsChange, [fetchRows(), send]);
    expect(next[1].kindConfig.arguments).toEqual({ row: '{{output:1:rows.json}}' });
    expect(next[1].dependsOnStepIds).toEqual([1]);
  });

  it('shows the server reason and changes nothing when the types do not fit', async () => {
    answers({ ok: false, reason: REASON, note: null });
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={twoGroups()}
        blocks={blocks}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    await drag('handle:1:out:rows', `handle:${B}:in:invoice`);

    expect(await screen.findByText(REASON)).toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith(REASON);
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('says a loop is a loop and changes nothing', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const looping = [
      fetchRows(),
      member(A, 2, 'summarise'),
      member(A, 3, 'send_invoice', { dependsOnStepIds: [2] }),
      member(B, 4, 'summarise', { dependsOnStepIds: [3] }),
      member(B, 5, 'send_invoice', { dependsOnStepIds: [4] }),
    ];
    renderPage(<Host initial={looping} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />);

    await drag(`handle:${B}:out:sent`, `handle:${A}:in:invoice`);

    expect(await screen.findByText(/that would make the workflow loop back on itself/)).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('re-points a bound port: the new source replaces the old one and the dependency it created', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const entry = { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } };
    const bound = twoGroups().map((s) =>
      s.composite?.instance === B
        ? { ...s, portBindings: entry, dependsOnStepIds: s.id === 5 ? [4, 1] : s.dependsOnStepIds }
        : s,
    );
    renderPage(<Host initial={bound} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />);

    await drag(`handle:${A}:out:sent`, `handle:${B}:in:invoice`);

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const next = updated(onStepsChange, bound);
    expect(mapsOf(next, B)[1]).toEqual({
      invoice: { output: { step: 3, file: 'sent.json' }, creates_dependency: true },
    });
    expect(next.find((s) => s.id === 5)?.dependsOnStepIds).toEqual([4, 3]);
  });

  it('deleting a bind edge removes the binding and the dependency it created', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    const entry = { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } };
    const bound = twoGroups().map((s) =>
      s.composite?.instance === B
        ? { ...s, portBindings: entry, dependsOnStepIds: s.id === 5 ? [4, 1] : s.dependsOnStepIds }
        : s,
    );
    renderPage(
      <Host
        initial={bound}
        blocks={blocks}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    fireEvent.click(await screen.findByLabelText('Fetch rows feeds invoice of Invoice flow'));
    await userEvent.click(await screen.findByRole('button', { name: /Remove binding/ }));

    const next = updated(onStepsChange, bound);
    expect(mapsOf(next, B)).toEqual([{}, {}]);
    expect(next.find((s) => s.id === 5)?.dependsOnStepIds).toEqual([4]);
    expect(announce).toHaveBeenCalledWith('Invoice flow no longer reads invoice');
  });

  it('keeps a legacy group, a read-only canvas and a canvas without the action flag from connecting', async () => {
    const legacy = twoGroups().map((s) => (s.composite ? { ...s, portBindings: null } : s));
    const view = renderPage(<Host initial={legacy} blocks={blocks} projectId={1} actionsEnabled />);
    expect(await screen.findByTestId(`handle:${A}:in:invoice`)).not.toHaveClass('connectable');
    view.unmount();

    const { unmount: unmountReadOnly } = renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled readOnly />,
    );
    expect(await screen.findByTestId(`handle:${A}:in:invoice`)).not.toHaveClass('connectable');
    unmountReadOnly();

    const { unmount: unmountUnflagged } = renderPage(<Host initial={twoGroups()} blocks={blocks} projectId={1} />);
    expect(await screen.findByTestId(`handle:${A}:in:invoice`)).not.toHaveClass('connectable');
    unmountUnflagged();

    renderPage(<Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled />);
    expect(await screen.findByTestId(`handle:${A}:in:invoice`)).toHaveClass('connectable');
  });

  it("puts an expanded frame's handles on its edge, outside the scrolling row of port chips", async () => {
    renderPage(<Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled />);

    await userEvent.click(screen.getAllByRole('button', { name: 'Expand Invoice flow' })[0]);

    const input = await screen.findByTestId(`handle:${A}:in:invoice`);
    const output = screen.getByTestId(`handle:${A}:out:sent`);
    expect(input).toHaveClass('connectable');
    expect(output).toHaveClass('connectable');
    expect(input).toHaveStyle({ top: '14px' });
    const frame = screen.getByRole('group', { name: /Group Invoice flow, 2 steps, 0 problems, expanded/ });
    const chip = within(frame).getByRole('group', { name: 'Input invoice, type string, not connected' });
    expect(chip).not.toContainElement(input);
    expect(within(frame).getAllByTestId(/^handle:/)).toHaveLength(2);
  });

  it('binds and unbinds a port from its menu, without a mouse, announcing each', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={twoGroups()}
        blocks={blocks}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]);
    const menu = await screen.findByRole('menu');
    await userEvent.click(within(menu).getByRole('menuitem', { name: 'Fetch rows: rows (list<row>)' }));

    await waitFor(() => expect(announce).toHaveBeenCalledWith('Invoice flow now reads invoice from Fetch rows: rows.'));
    expect(mapsOf(updated(onStepsChange, twoGroups()), A)[0]).toEqual({
      invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true },
    });

    await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]);
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Remove binding' }));

    expect(announce).toHaveBeenCalledWith('Invoice flow no longer reads invoice');
    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(2));
  });

  it('sets a typed value on a port from its menu', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={twoGroups()}
        blocks={blocks}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]);
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Set a value…' }));
    await userEvent.type(await screen.findByRole('textbox', { name: 'Value for invoice of Invoice flow' }), 'INV-7');
    await userEvent.click(screen.getByRole('button', { name: 'Use value' }));

    expect(mapsOf(updated(onStepsChange, twoGroups()), A)).toEqual([
      { invoice: { literal: 'INV-7' } },
      { invoice: { literal: 'INV-7' } },
    ]);
    expect(announce).toHaveBeenCalledWith('Invoice flow now reads invoice as the value you typed');
  });

  it('keeps a typed value within the 4096 bytes the server stores', async () => {
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );

    await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]);
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Set a value…' }));
    await userEvent.click(await screen.findByRole('textbox', { name: 'Value for invoice of Invoice flow' }));
    await userEvent.paste('é'.repeat(2100));
    await userEvent.click(screen.getByRole('button', { name: 'Use value' }));

    expect(mapsOf(updated(onStepsChange, twoGroups()), A)[0]).toEqual({ invoice: { literal: 'é'.repeat(2048) } });
  });

  const planMd = [{ name: 'plan.md', assetType: 'file' as const, required: true }];
  const withAgent = (outputs: Step['outputAssetSpecs']) => [
    ...twoGroups(),
    step(6, 'Draft plan', { outputAssetSpecs: outputs }),
  ];

  it("connects an agent step's one declared output file to a group in port by drag", async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={withAgent(planMd)} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );

    await drag('handle:6:out', `handle:${B}:in:invoice`);

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    expect(mapsOf(updated(onStepsChange, withAgent(planMd)), B)[0]).toEqual({
      invoice: { output: { step: 6, file: 'plan.md' }, creates_dependency: true },
    });
  });

  it('sends the agent file with the type a text file has, and asks the server about it', async () => {
    const fetchSpy = answers(fits);
    renderPage(<Host initial={withAgent(planMd)} blocks={blocks} projectId={1} actionsEnabled />);

    await drag('handle:6:out', `handle:${B}:in:invoice`);

    await waitFor(() => expect(fetchSpy).toHaveBeenCalled());
    const pairs = fetchSpy.mock.calls.flatMap(([, init]) => JSON.parse(String(init?.body)).pairs);
    expect(pairs).toContainEqual({
      from: 'aixle/string@1',
      to: 'string',
      file: 'plan.md',
      json_argument: true,
    });
  });

  it('sends the agent to the Bind to… menu when it declares several output files', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const two = [...planMd, { name: 'notes.md', assetType: 'file' as const, required: false }];
    renderPage(
      <Host initial={withAgent(two)} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );

    await drag('handle:6:out', `handle:${B}:in:invoice`);

    expect(await screen.findByText("Choose the file from the input's Bind to… menu")).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();

    await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[1]);
    const menu = await screen.findByRole('menu');
    expect(within(menu).getByRole('menuitem', { name: 'Draft plan: plan.md (aixle/string@1)' })).toBeInTheDocument();
    expect(within(menu).getByRole('menuitem', { name: 'Draft plan: notes.md (aixle/string@1)' })).toBeInTheDocument();
  });

  it('offers an agent output in the menu, binds it, and offers nothing for a step with no declared output', async () => {
    answers(fits);
    const onStepsChange = vi.fn();
    const initial = [...withAgent(planMd), step(7, 'Silent agent')];
    renderPage(<Host initial={initial} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />);

    await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]);
    const menu = await screen.findByRole('menu');
    expect(within(menu).queryByText(/Silent agent/)).not.toBeInTheDocument();
    await userEvent.click(within(menu).getByRole('menuitem', { name: 'Draft plan: plan.md (aixle/string@1)' }));

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    expect(mapsOf(updated(onStepsChange, initial), A)[0]).toEqual({
      invoice: { output: { step: 6, file: 'plan.md' }, creates_dependency: true },
    });
  });

  it('explains a refusal already cached when the drag ends, and changes nothing', async () => {
    const fetchSpy = answers({ ok: false, reason: REASON, note: null });
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );
    const target = await screen.findByTestId(`handle:${B}:in:invoice`);
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => target });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [target] });

    fireEvent.mouseDown(await screen.findByTestId('handle:1:out:rows'), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, { clientX: 20, clientY: 20 });
    await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(1));
    await act(async () => {
      await Promise.resolve();
    });
    fireEvent.mouseMove(document, { clientX: 50, clientY: 50 });
    fireEvent.mouseUp(document, { clientX: 50, clientY: 50 });

    expect(await screen.findByText(REASON)).toBeInTheDocument();
    expect(fetchSpy).toHaveBeenCalledTimes(1);
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('says the check could not be reached when the endpoint fails, and writes nothing', async () => {
    answerFetch({ [ROUTE]: jsonResponse({ error: 'down' }, 500) });
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );

    await drag('handle:1:out:rows', `handle:${B}:in:invoice`);

    expect(await screen.findByText('The type check could not be reached. Try again.')).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('cannot reach the check without a project, and writes nothing', async () => {
    const onStepsChange = vi.fn();
    renderPage(<Host initial={twoGroups()} blocks={blocks} actionsEnabled onStepsChange={onStepsChange} />);

    await drag('handle:1:out:rows', `handle:${B}:in:invoice`);

    expect(await screen.findByText('The type check could not be reached. Try again.')).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('applies only the latest of two drops that finish out of order', async () => {
    const releases: (() => void)[] = [];
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      const pairs = JSON.parse(String(init?.body)).pairs as { from: string }[];
      if (pairs[0].from === 'list<row>') return jsonResponse({ verdicts: pairs.map(() => fits) });
      await new Promise<void>((resolve) => releases.push(resolve));
      return jsonResponse({ verdicts: pairs.map(() => fits) });
    });
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );

    await drag(`handle:${A}:out:sent`, `handle:${B}:in:invoice`);
    await drag('handle:1:out:rows', `handle:${B}:in:invoice`);
    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    await act(async () => {
      releases.forEach((release) => release());
    });

    expect(onStepsChange).toHaveBeenCalledTimes(1);
    expect(mapsOf(updated(onStepsChange, twoGroups()), B)[0]?.invoice.output?.step).toBe(1);
  });

  it('removes a binding with the Delete key on its selected edge', async () => {
    const onStepsChange = vi.fn();
    const entry = { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } };
    const bound = twoGroups().map((s) => (s.composite?.instance === B ? { ...s, portBindings: entry } : s));
    renderPage(<Host initial={bound} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />);

    const edge = await screen.findByLabelText('Fetch rows feeds invoice of Invoice flow');
    fireEvent.click(edge);
    edge.focus();
    await userEvent.keyboard('{Delete}');

    expect(mapsOf(updated(onStepsChange, bound), B)).toEqual([{}, {}]);
  });

  it('neither selects nor deletes a bind edge while port wiring is off', async () => {
    const entry = { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } };
    const bound = twoGroups().map((s) => (s.composite?.instance === B ? { ...s, portBindings: entry } : s));
    renderPage(<Host initial={bound} blocks={blocks} projectId={1} />);

    fireEvent.click(await screen.findByLabelText('Fetch rows feeds invoice of Invoice flow'));

    expect(screen.queryByRole('button', { name: /Remove binding/ })).not.toBeInTheDocument();
  });

  it('returns focus to the menu button when the typed-value form is cancelled or escaped', async () => {
    const onStepsChange = vi.fn();
    renderPage(
      <Host initial={twoGroups()} blocks={blocks} projectId={1} actionsEnabled onStepsChange={onStepsChange} />,
    );
    const open = async () => {
      await userEvent.click(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]);
      await userEvent.click(await screen.findByRole('menuitem', { name: 'Set a value…' }));
    };

    await open();
    await userEvent.keyboard('{Escape}');
    await waitFor(() =>
      expect(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]).toHaveFocus(),
    );

    await open();
    await userEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    await waitFor(() =>
      expect(screen.getAllByRole('button', { name: 'Bind invoice of Invoice flow to…' })[0]).toHaveFocus(),
    );
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it("keeps the argument ports of an expanded stored instance's action step out of drags", async () => {
    const innerAction = (instance: string, portBindings: Step['portBindings']) => [
      fetchRows(),
      member(instance, 2, 'summarise', { portBindings }),
      member(instance, 3, 'send_invoice', {
        kind: 'action',
        kindConfig: { target: 'mcp_tool', block: 'send', arguments: {}, effect: 'send' },
        dependsOnStepIds: [2],
        portBindings,
      }),
    ];
    const open = async () => userEvent.click(await screen.findByRole('button', { name: 'Expand Invoice flow' }));

    const { unmount: unmountStored } = renderPage(
      <Host initial={innerAction(A, {})} blocks={[fetchBlock, sendBlock, flow]} projectId={1} actionsEnabled />,
    );
    await open();
    expect(await screen.findByTestId('handle:3:in:row')).not.toHaveClass('connectable');
    unmountStored();

    renderPage(
      <Host initial={innerAction(A, null)} blocks={[fetchBlock, sendBlock, flow]} projectId={1} actionsEnabled />,
    );
    await open();
    expect(await screen.findByTestId('handle:3:in:row')).toHaveClass('connectable');
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas start node', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
    notifications.clean();
  });
  afterEach(() => {
    restoreResizeObserver();
    vi.restoreAllMocks();
  });

  const B = '22222222-2222-4222-8222-222222222222';
  const flow = buildCompositeBlock();
  const ROUTE = 'POST /api/v1/projects/1/blocks/port_check';
  const fits = { ok: true, reason: null, note: null };
  const outputs: StartOutput[] = [
    {
      key: 'period.last_week_start',
      type: 'aixle/date@1',
      label: 'Start of last week (Monday)',
      triggers: ['schedule'],
    },
    { key: 'webhook.payload', type: 'aixle/record@1', label: 'The request body (untrusted)', triggers: ['webhook'] },
  ];
  const group = () => [
    step(2, 'Summarise', { composite: { ref: flow.key, instance: B, node: 'summarise' }, portBindings: {} }),
    step(3, 'Send', {
      composite: { ref: flow.key, instance: B, node: 'send_invoice' },
      portBindings: {},
      dependsOnStepIds: [2],
    }),
  ];
  const answers = () =>
    answerFetch({
      [ROUTE]: (init?: RequestInit) => ({
        verdicts: (JSON.parse(String(init?.body)).pairs as unknown[]).map(() => fits),
      }),
    });

  async function drag(from: string, to: string) {
    const target = await screen.findByTestId(to);
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => target });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [target] });
    fireEvent.mouseDown(await screen.findByTestId(from), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, { clientX: 50, clientY: 50 });
    fireEvent.mouseUp(document, { clientX: 50, clientY: 50 });
  }

  it('names the start node by its outputs and shows each with a plain label and its type', async () => {
    renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);

    const node = await screen.findByRole('group', {
      name: 'Start, outputs: Start of last week (Monday) (aixle/date@1), from schedule; The request body (untrusted) (aixle/record@1), from webhook',
    });
    expect(node).toHaveTextContent('Schedule');
    const chip = within(node).getByRole('group', { name: 'Output Start of last week (Monday), type aixle/date@1' });
    expect(chip).toHaveTextContent(/^Start of last week \(Monday\) · date$/);
    expect(chip).toHaveAttribute('title', 'aixle/date@1');
    expect(screen.getByTestId('handle:start:out:ctx:period.last_week_start')).toHaveAttribute('data-family', 'time');
    expect(screen.getByTestId('handle:start:out:ctx:period.last_week_start')).toHaveAttribute('data-shape', 'hexagon');
    expect(node).toHaveTextContent('Webhook');
  });

  it('offers New node from this port… on out ports, group ports and Start outputs', async () => {
    answers();
    renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);
    const newNode = async (menu: string, title: string) => {
      await userEvent.click(await screen.findByRole('button', { name: menu }));
      await userEvent.click(await screen.findByRole('menuitem', { name: 'New node from this port…' }));
      expect(await screen.findByText(title)).toBeInTheDocument();
      await userEvent.keyboard('{Escape}');
      await waitFor(() => expect(screen.queryByText(title)).not.toBeInTheDocument());
    };

    await newNode('Bind invoice of Invoice flow to…', 'Connect to Invoice flow: invoice (string)');
    fireEvent.click(screen.getByRole('group', { name: /^Group Invoice flow/ }));
    await newNode('Port menu of sent on Invoice flow', 'Connect from Invoice flow: sent (string)');
    fireEvent.click(screen.getByRole('group', { name: /^Start, outputs/ }));
    await newNode(
      'Port menu of Start of last week (Monday) on Start',
      'Connect from Start: period.last_week_start (date)',
    );
  });

  it('offers New node from this port… only on a port a node can be started from', async () => {
    const { unmount } = renderPage(
      <Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />,
    );
    fireEvent.click(await screen.findByRole('group', { name: /^Group Invoice flow/ }));
    expect(await screen.findByRole('button', { name: 'Port menu of sent on Invoice flow' })).toBeInTheDocument();
    unmount();

    const withoutProducer = group().filter((s) => s.id === 2);
    renderPage(<Host initial={withoutProducer} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);
    const node = await screen.findByRole('group', { name: /^Group Invoice flow/ });
    fireEvent.click(node);
    await waitFor(() => expect(node).toHaveClass('selected'));
    await waitFor(() =>
      expect(screen.queryByRole('button', { name: 'Port menu of sent on Invoice flow' })).not.toBeInTheDocument(),
    );
  });

  it('shows the port menus of the Start outputs only while the Start node is selected', async () => {
    renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);
    const start = await screen.findByRole('group', { name: /^Start, outputs/ });

    expect(screen.queryByRole('button', { name: /^Port menu of .* on Start$/ })).not.toBeInTheDocument();
    fireEvent.click(start);
    expect(
      await screen.findByRole('button', { name: 'Port menu of Start of last week (Monday) on Start' }),
    ).toBeInTheDocument();
  });

  it("re-reads a group's handle positions when its ports arrive after the first measure", async () => {
    const { rerender } = renderPage(<Host initial={group()} blocks={[]} projectId={1} actionsEnabled />);
    await screen.findByRole('group', { name: /^Group / });
    updateInternalsSpy.mockClear();

    rerender(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled />);

    await screen.findByRole('group', { name: /^Group Invoice flow/ });
    await waitFor(() => expect(updateInternalsSpy).toHaveBeenCalledWith(expect.stringMatching(/^group:/)));
  });

  it('heads the run-form inputs Manual', async () => {
    const region = { key: 'input.region', type: 'aixle/string@1', label: 'Region', triggers: ['manual'] };
    renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={[region]} />);

    const node = await screen.findByRole('group', { name: 'Start, outputs: Region (aixle/string@1), from manual' });
    expect(node).toHaveTextContent('Manual');
    expect(node).not.toHaveTextContent('manual');
  });

  it('fits the view again, once, when the start node arrives after the first fit', async () => {
    const { rerender } = renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled />);
    await screen.findByRole('group', { name: /^Group Invoice flow/ });
    fitViewSpy.mockClear();

    rerender(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);
    await screen.findByRole('group', { name: /^Start, outputs/ });
    await waitFor(() => expect(fitViewSpy).toHaveBeenCalledWith({ duration: 0 }));

    rerender(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={[...outputs]} />);
    await screen.findByRole('group', { name: /^Start, outputs/ });
    expect(fitViewSpy).toHaveBeenCalledTimes(1);
  });

  it('fits once when the block list and the start node arrive in the same render', async () => {
    const { rerender } = renderPage(<Host initial={group()} blocks={[]} projectId={1} actionsEnabled />);
    await screen.findByRole('group', { name: /^Group / });
    fitViewSpy.mockClear();

    rerender(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);

    await screen.findByRole('group', { name: /^Start, outputs/ });
    await screen.findByRole('group', { name: /^Group Invoice flow/ });
    await waitFor(() => expect(fitViewSpy).toHaveBeenCalledWith({ duration: 0 }));
    expect(fitViewSpy).toHaveBeenCalledTimes(1);
  });

  it('does not fit again for a start node that was there from the first render', async () => {
    renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);
    await screen.findByRole('group', { name: /^Start, outputs/ });
    expect(fitViewSpy).not.toHaveBeenCalled();
  });

  it('leaves the view alone when the start node arrives after the person moved it', async () => {
    const { rerender } = renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled />);
    const node = await screen.findByRole('group', { name: /^Group Invoice flow/ });
    fitViewSpy.mockClear();

    fireEvent.wheel(node, { deltaY: -100, ctrlKey: true });
    rerender(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);

    await screen.findByRole('group', { name: /^Start, outputs/ });
    expect(fitViewSpy).not.toHaveBeenCalled();
  });

  it('shows a hint and no outputs for a workflow without triggers, and nothing without a start list', async () => {
    const { unmount } = renderPage(
      <Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startOutputs={[]} />,
    );
    expect(await screen.findByRole('group', { name: 'Start, no outputs yet' })).toHaveTextContent(
      'Add a trigger to give this flow a start (schedule, webhook…)',
    );
    unmount();

    renderPage(<Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled />);
    await screen.findByRole('group', { name: /^Group Invoice flow/ });
    expect(screen.queryByRole('group', { name: /^Start/ })).not.toBeInTheDocument();
  });

  it('connects a start output to a group input as a context binding', async () => {
    const fetchSpy = answers();
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={group()}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    await drag('handle:start:out:ctx:period.last_week_start', `handle:${B}:in:invoice`);

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const next = onStepsChange.mock.calls[0][0](group()) as Step[];
    expect(next.map((s) => s.portBindings)).toEqual([
      { invoice: { context: 'period.last_week_start' } },
      { invoice: { context: 'period.last_week_start' } },
    ]);
    expect(next.map((s) => s.dependsOnStepIds)).toEqual([[], [2]]);
    const [, init] = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/blocks/port_check')) as [
      string,
      RequestInit,
    ];
    expect(JSON.parse(String(init.body)).pairs).toContainEqual({
      from: 'aixle/date@1',
      to: 'string',
      json_argument: true,
    });
    expect(announce).toHaveBeenCalledWith(expect.stringContaining('Start of last week (Monday)'));
    expect(await screen.findByLabelText('Start feeds invoice of Invoice flow')).toBeInTheDocument();
  });

  it('shows the server reason and changes nothing when the start output does not fit', async () => {
    const reason = 'This input takes a text, but the output is a date.';
    answerFetch({
      [ROUTE]: (init?: RequestInit) => ({
        verdicts: (JSON.parse(String(init?.body)).pairs as unknown[]).map(() => ({ ok: false, reason, note: null })),
      }),
    });
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={group()}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
      />,
    );

    await drag('handle:start:out:ctx:period.last_week_start', `handle:${B}:in:invoice`);

    expect(await screen.findByText(reason)).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('offers the start outputs in the Bind to… menu and writes the same context binding', async () => {
    answers();
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={group()}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
      />,
    );

    await userEvent.click(await screen.findByRole('button', { name: 'Bind invoice of Invoice flow to…' }));
    await userEvent.click(
      await screen.findByRole('menuitem', { name: 'Start: Start of last week (Monday) (aixle/date@1)' }),
    );

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const next = onStepsChange.mock.calls[0][0](group()) as Step[];
    expect(next.map((s) => s.portBindings)).toEqual([
      { invoice: { context: 'period.last_week_start' } },
      { invoice: { context: 'period.last_week_start' } },
    ]);
  });

  it('is not selectable, deletable or movable, and its handles take no drag on a read-only canvas', async () => {
    const onSelect = vi.fn();
    const onRequestDelete = vi.fn();
    renderPage(
      <Host
        initial={group()}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        readOnly
        startOutputs={outputs}
        onRequestDelete={onRequestDelete}
        onSelect={onSelect}
      />,
    );

    const node = await screen.findByRole('group', { name: /^Start, outputs/ });
    fireEvent.click(node);
    fireEvent.keyDown(node, { key: 'Delete' });

    expect(onRequestDelete).not.toHaveBeenCalled();
    expect(screen.getByText('Selected: none')).toBeInTheDocument();
    expect(await screen.findByTestId('handle:start:out:ctx:webhook.payload')).not.toHaveClass('connectable');
    expect(onSelect).not.toHaveBeenCalled();
  });

  it('does not select or delete a step for a click or the Delete key on the start node when editable', async () => {
    const onRequestDelete = vi.fn();
    const onSelect = vi.fn();
    renderPage(
      <Host
        initial={group()}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onRequestDelete={onRequestDelete}
        onSelect={onSelect}
      />,
    );

    const node = await screen.findByRole('group', { name: /^Start, outputs/ });
    fireEvent.click(node);
    fireEvent.keyDown(node, { key: 'Delete' });

    expect(onRequestDelete).not.toHaveBeenCalled();
    expect(onSelect).not.toHaveBeenCalled();
  });

  const startBound = (context: string) => group().map((s) => ({ ...s, portBindings: { invoice: { context } } }));

  it('says the outputs could not be loaded, without the no-trigger hint, and retries on request', async () => {
    const onRetryStart = vi.fn();
    renderPage(
      <Host initial={group()} blocks={[flow]} projectId={1} actionsEnabled startError onRetryStart={onRetryStart} />,
    );

    const node = await screen.findByRole('group', { name: 'Start, the trigger outputs could not be loaded' });
    expect(node).toHaveTextContent('Could not load the trigger outputs. Try again');
    expect(node).not.toHaveTextContent('Add a trigger');
    await userEvent.click(within(node).getByRole('button', { name: 'Try again' }));
    expect(onRetryStart).toHaveBeenCalledTimes(1);
  });

  it('draws a stored sub-path from the record output and a missing key as an invalid edge', async () => {
    const { unmount } = renderPage(
      <Host
        initial={startBound('webhook.payload.customer.id')}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
      />,
    );
    expect(await screen.findByLabelText('Start feeds invoice of Invoice flow')).toBeInTheDocument();
    unmount();

    renderPage(
      <Host
        initial={startBound('period.week_start')}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
      />,
    );
    expect(
      await screen.findByLabelText('Start feeds invoice of Invoice flow, no trigger provides period.week_start'),
    ).toBeInTheDocument();
    expect(screen.getByRole('group', { name: /period\.week_start, not provided by any trigger/ })).toBeInTheDocument();
  });

  it('disconnects a start edge from every member and adds no dependency back', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    const bound = startBound('period.last_week_start');
    renderPage(
      <Host
        initial={bound}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    fireEvent.click(await screen.findByLabelText('Start feeds invoice of Invoice flow'));
    await userEvent.click(await screen.findByRole('button', { name: /Remove binding/ }));

    const next = onStepsChange.mock.calls[0][0](bound) as Step[];
    expect(next.map((s) => s.portBindings)).toEqual([{}, {}]);
    expect(next.map((s) => s.dependsOnStepIds)).toEqual([[], [2]]);
    expect(announce).toHaveBeenCalledWith('Invoice flow no longer reads invoice');
  });

  it('re-points a port from a step output to a start output and back, dropping the dependency it created', async () => {
    answers();
    const fetchRows = step(1, 'Fetch rows', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: 'fetch', arguments: {}, effect: 'read' },
      outputAssetSpecs: [{ name: 'rows.json', assetType: 'file' as const, required: true }],
    });
    const fetchBlock = block('fetch', { in: {}, out: { rows: 'string' } });
    const viaStep = group().map((s) => ({
      ...s,
      portBindings: { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } },
      dependsOnStepIds: s.id === 3 ? [2, 1] : [],
    }));
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={[fetchRows, ...viaStep]}
        blocks={[fetchBlock, flow]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
      />,
    );

    await drag('handle:start:out:ctx:period.last_week_start', `handle:${B}:in:invoice`);

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(1));
    const toStart = onStepsChange.mock.calls[0][0]([fetchRows, ...viaStep]) as Step[];
    const members = toStart.filter((s) => s.composite);
    expect(members.map((s) => s.portBindings)).toEqual(
      Array(2).fill({ invoice: { context: 'period.last_week_start' } }),
    );
    expect(members.map((s) => s.dependsOnStepIds)).toEqual([[], [2]]);

    await drag('handle:1:out:rows', `handle:${B}:in:invoice`);
    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(2));
    const back = onStepsChange.mock.calls[1][0](toStart) as Step[];
    expect(back.find((s) => s.id === 3)?.portBindings).toEqual({
      invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true },
    });
    expect(back.find((s) => s.id === 3)?.dependsOnStepIds).toEqual([2, 1]);
  });

  it('refuses a start output dropped on an action step input', async () => {
    answers();
    const send = step(5, 'Send row', {
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: 'send', arguments: {}, effect: 'send' },
    });
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={[send]}
        blocks={[block('send', { in: { row: 'row' }, out: {} })]}
        projectId={1}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
      />,
    );

    await drag('handle:start:out:ctx:webhook.payload', 'handle:5:in:row');

    expect(await screen.findByText('The start outputs connect to the inputs of a block group')).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('refuses a start connection when there is no project to ask', async () => {
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={group()}
        blocks={[flow]}
        projectId={null}
        actionsEnabled
        startOutputs={outputs}
        onStepsChange={onStepsChange}
      />,
    );

    await drag('handle:start:out:ctx:period.last_week_start', `handle:${B}:in:invoice`);

    expect(await screen.findByText('The type check could not be reached. Try again.')).toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('keeps the start node level with the steps after Tidy up', async () => {
    const scattered = group().map((s, i) => ({ ...s, canvasPosition: { x: 900 - i * 7, y: 400 + i * 3 } }));
    renderPage(<Host initial={scattered} blocks={[flow]} projectId={1} actionsEnabled startOutputs={outputs} />);

    await userEvent.click(screen.getByRole('button', { name: 'Tidy up' }));

    expect(await screen.findByRole('group', { name: /^Start, outputs/ })).toBeInTheDocument();
    expect(screen.getByTestId('handle:start:out:ctx:webhook.payload')).toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas dropping a block from the library', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const transfer = (key: string | null) => ({
    types: key === null ? ['Files'] : [BLOCK_DRAG_TYPE],
    getData: (type: string) => (type === BLOCK_DRAG_TYPE && key !== null ? key : ''),
    dropEffect: '',
  });
  const canvas = () => screen.getByRole('region', { name: 'Workflow canvas' });
  const dropAt = (key: string | null, point = { clientX: 300, clientY: 200 }) =>
    fireEvent.drop(canvas(), { dataTransfer: transfer(key), ...point });

  it('dropping a composite inserts it at the drop position, without a step to follow', () => {
    const onInsertComposite = vi.fn();
    const flow = buildCompositeBlock();
    renderPage(
      <Host
        initial={steps}
        blocks={[flow]}
        selected={2}
        actionsEnabled
        blocksStatus="ready"
        onInsertComposite={onInsertComposite}
      />,
    );

    dropAt(flow.key);

    expect(onInsertComposite).toHaveBeenCalledTimes(1);
    expect(onInsertComposite).toHaveBeenCalledWith(flow, { x: expect.any(Number), y: expect.any(Number) }, null);
  });

  it('dropping an action block adds a step at the drop position and announces it', () => {
    const announce = vi.fn();
    const block = buildBlock({ key: 'fetch@1', label: 'Fetch' });
    renderPage(<Host initial={steps} blocks={[block]} actionsEnabled blocksStatus="ready" announce={announce} />);

    dropAt('fetch@1');

    expect(screen.getByRole('list', { name: 'Draft positions' })).toHaveTextContent(/Fetch: /);
    expect(announce).toHaveBeenCalledWith('Fetch added');
  });

  it('dropping an unknown key does nothing', () => {
    const onStepsChange = vi.fn();
    const onInsertComposite = vi.fn();
    renderPage(
      <Host
        initial={steps}
        blocks={[buildBlock({ label: 'Fetch' })]}
        actionsEnabled
        blocksStatus="ready"
        onStepsChange={onStepsChange}
        onInsertComposite={onInsertComposite}
      />,
    );

    dropAt('nope@1');
    dropAt(null);

    expect(onStepsChange).not.toHaveBeenCalled();
    expect(onInsertComposite).not.toHaveBeenCalled();
  });

  it('refuses a block that click refuses, with the same reason', () => {
    const announce = vi.fn();
    const onStepsChange = vi.fn();
    const block = buildBlock({
      key: 'fetch@1',
      label: 'Fetch',
      available: false,
      unavailableReason: 'Needs a connection',
    });
    renderPage(
      <Host
        initial={steps}
        blocks={[block]}
        actionsEnabled
        blocksStatus="ready"
        announce={announce}
        onStepsChange={onStepsChange}
      />,
    );

    dropAt('fetch@1');

    expect(onStepsChange).not.toHaveBeenCalled();
    expect(announce).toHaveBeenCalledWith('Fetch was not added: Needs a connection');
  });

  it('does not accept a drop when read-only', () => {
    const onStepsChange = vi.fn();
    const block = buildBlock({ key: 'fetch@1', label: 'Fetch' });
    renderPage(
      <Host
        initial={steps}
        blocks={[block]}
        readOnly
        actionsEnabled
        blocksStatus="ready"
        onStepsChange={onStepsChange}
      />,
    );

    dropAt('fetch@1');

    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('shows a drop target while a block is dragged over, and ignores a foreign drag', () => {
    renderPage(<Host initial={steps} blocks={[buildBlock({ label: 'Fetch' })]} actionsEnabled blocksStatus="ready" />);

    const foreign = fireEvent.dragOver(canvas(), { dataTransfer: transfer(null) });
    expect(foreign).toBe(true);
    expect(canvas()).not.toHaveAttribute('data-drop-active');

    const accepted = fireEvent.dragOver(canvas(), { dataTransfer: transfer('fetch@1') });
    expect(accepted).toBe(false);
    expect(canvas()).toHaveAttribute('data-drop-active', 'true');

    fireEvent.dragLeave(canvas(), { relatedTarget: document.body });
    expect(canvas()).not.toHaveAttribute('data-drop-active');
  });

  it('creates at the drop position even when dropped on an existing node, without a dependency', () => {
    const block = buildBlock({ key: 'fetch@1', label: 'Fetch' });
    renderPage(<Host initial={steps} blocks={[block]} actionsEnabled blocksStatus="ready" />);

    fireEvent.drop(screen.getByRole('group', { name: nodeName('Session', 'Draft spec') }), {
      dataTransfer: transfer('fetch@1'),
      clientX: 10,
      clientY: 10,
    });

    expect(screen.getByRole('list', { name: 'Draft positions' })).toHaveTextContent(/Fetch: /);
    expect(screen.queryByRole('group', { name: /^Action Fetch, runs after/ })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas loops', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const clients = step(1, 'List the clients', {
    outputAssetSpecs: [{ name: 'clients.json', assetType: 'file', required: true }],
  });
  const plain = [clients, step(2, 'Write the card', { dependsOnStepIds: [1] }), step(3, 'Send the card')];
  const loop = step(5, 'Per client', {
    kind: 'run_workflow',
    kindConfig: { workflowId: 40, forEach: { items: {}, maxItems: 25, maxParallel: 3, onItemFailure: 'continue' } },
  });

  interface ShowProps {
    steps?: Step[];
    logicEnabled?: boolean;
    dirty?: boolean;
    readOnly?: boolean;
    selection?: number | null;
    onLoopMade?: (stepId: number) => void;
  }

  function show({
    steps: given = plain,
    logicEnabled = true,
    dirty = false,
    readOnly = false,
    ...rest
  }: ShowProps = {}) {
    renderPage(
      <div style={{ width: 1200, height: 600 }}>
        <WorkflowCanvas
          steps={given}
          issues={[]}
          blocks={[]}
          actionsEnabled
          logicEnabled={logicEnabled}
          selection={rest.selection == null ? null : { mode: 'session', sessionId: rest.selection }}
          readOnly={readOnly}
          onSelect={vi.fn()}
          onStepsChange={vi.fn()}
          onLoopMade={rest.onLoopMade}
          projectId={7}
          workflowId={3}
          workflowName="Invoices"
          dirty={dirty}
        />
      </div>,
    );
  }

  const pick = (name: string, after = '') =>
    fireEvent.click(screen.getByRole('group', { name: nodeName('Session', name, after) }), { shiftKey: true });

  it('offers Make loop for picked steps, and only with the Logic nodes flag', () => {
    show({ logicEnabled: false });
    pick('Write the card', 'List the clients');
    expect(screen.queryByRole('button', { name: 'Make loop' })).not.toBeInTheDocument();
  });

  it('offers nothing to make a loop of while no step is picked or selected', () => {
    show();

    expect(screen.queryByRole('button', { name: 'Make loop' })).not.toBeInTheDocument();
  });

  it('offers Make loop once a step is picked, and is not offered while read-only', () => {
    show();
    pick('Write the card', 'List the clients');
    expect(screen.getByRole('button', { name: 'Make loop' })).toBeInTheDocument();
  });

  it('offers Make loop for the step a keyboard user selected', () => {
    show({ selection: 3 });

    expect(screen.getByRole('button', { name: 'Make loop' })).toBeInTheDocument();
  });

  it('is not offered to a read-only canvas', () => {
    show({ readOnly: true, selection: 3 });

    expect(screen.queryByRole('button', { name: 'Make loop' })).not.toBeInTheDocument();
  });

  it('offers Make loop in the context menu of a step, for that step', async () => {
    show();

    fireEvent.contextMenu(screen.getByRole('group', { name: nodeName('Session', 'Send the card') }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Make loop' }));

    const dialog = await screen.findByRole('dialog', { name: 'Make loop' });
    expect(within(dialog).getByRole('checkbox', { name: 'Send the card' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'Write the card' })).not.toBeChecked();
  });

  it('has no Make loop in the context menu without the flag', () => {
    show({ logicEnabled: false });

    fireEvent.contextMenu(screen.getByRole('group', { name: nodeName('Session', 'Send the card') }));

    expect(screen.queryByRole('menuitem', { name: 'Make loop' })).not.toBeInTheDocument();
  });

  it('asks to save first while the draft has changes', async () => {
    show({ dirty: true, selection: 3 });

    await userEvent.click(screen.getByRole('button', { name: 'Make loop' }));

    const dialog = await screen.findByRole('dialog', { name: 'Make loop' });
    expect(within(dialog).getByText('Save the workflow first')).toBeInTheDocument();
  });

  it('makes the loop from the picked steps and tells the builder which node to select', async () => {
    const plan = {
      bodySteps: [{ key: 'write_the_card', name: 'Write the card', kind: 'agent', dependsOn: [] }],
      bodyInputs: [{ name: 'item', label: 'Item', type: 'aixle/record@1', required: true, boundTo: null }],
      node: { kindConfig: {}, position: { x: 0, y: 0 } },
      collects: [],
      dependencies: [1],
      repoints: [],
      warnings: [],
    };
    answerFetch({
      'POST /company/projects/7/workflows/3/loops/preview': { plan },
      'POST /company/projects/7/workflows/3/loops': () => jsonResponse({ bodyId: 40, nodeStepId: 99, plan }, 201),
    });
    const onLoopMade = vi.fn();
    show({ onLoopMade });
    pick('Write the card', 'List the clients');
    await userEvent.click(screen.getByRole('button', { name: 'Make loop' }));
    const dialog = await screen.findByRole('dialog', { name: 'Make loop' });
    await userEvent.click(within(dialog).getByRole('combobox', { name: 'Items' }));
    await userEvent.click(await screen.findByRole('option', { name: 'List the clients: clients.json' }));
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Name' }), 'Per client');
    await waitFor(() => expect(within(dialog).getByRole('button', { name: 'Create loop' })).toBeEnabled());

    await userEvent.click(within(dialog).getByRole('button', { name: 'Create loop' }));

    await waitFor(() => expect(onLoopMade).toHaveBeenCalledWith(99));
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Make loop' })).not.toBeInTheDocument());
  });

  const body = {
    bodyId: 40,
    name: 'Invoices / Per client',
    available: true,
    editPath: '/company/projects/7/workflows/40/builder',
    steps: [{ key: '11', name: 'Write the card', kind: 'agent', position: null, dependsOn: [] }],
  };

  it('shows the body in a read-only frame when the loop node is expanded, and hides it again', async () => {
    const calls = answerFetch({ 'GET /company/projects/7/workflows/3/loop_body': body });
    show({ steps: [...plain, loop] });
    expect(screen.queryByRole('list', { name: 'Steps of the body' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Show the body of Per client' }));

    const steps = await screen.findByRole('list', { name: 'Steps of the body' });
    expect(within(steps).getByRole('listitem')).toHaveTextContent('Write the card, agent');
    expect(String(calls.mock.calls[0][0])).toBe('/company/projects/7/workflows/3/loop_body?step_id=5');
    const frame = screen.getByRole('group', { name: 'Body of Per client, read only' });
    expect(frame).not.toHaveClass('draggable');
    expect(frame).not.toHaveClass('selectable');
    expect(screen.getByRole('link', { name: 'Open body' })).toHaveAttribute('href', body.editPath);

    await userEvent.click(screen.getByRole('button', { name: 'Hide the body of Per client' }));

    expect(screen.queryByRole('list', { name: 'Steps of the body' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Show the body of Per client' })).toHaveAttribute(
      'aria-expanded',
      'false',
    );
  });

  it('expands from the keyboard', async () => {
    answerFetch({ 'GET /company/projects/7/workflows/3/loop_body': body });
    show({ steps: [...plain, loop] });
    act(() => screen.getByRole('button', { name: 'Show the body of Per client' }).focus());

    await userEvent.keyboard('{Enter}');

    expect(await screen.findByRole('list', { name: 'Steps of the body' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Hide the body of Per client' })).toHaveFocus();
  });

  it('says Body unavailable for a body that is archived or hidden', async () => {
    answerFetch({
      'GET /company/projects/7/workflows/3/loop_body': {
        bodyId: 40,
        name: null,
        available: false,
        editPath: null,
        steps: [],
      },
    });
    show({ steps: [...plain, loop] });

    await userEvent.click(screen.getByRole('button', { name: 'Show the body of Per client' }));

    expect(await screen.findByText('Body unavailable')).toBeInTheDocument();
  });

  it('offers no toggle on a step that is not a loop', () => {
    show();

    expect(screen.queryByRole('button', { name: /^Show the body of/ })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas creating by drag', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
    notifications.clean();
  });
  afterEach(() => {
    restoreResizeObserver();
    vi.restoreAllMocks();
  });

  const TEXT = 'aixle/string@1';
  const ROUTE = 'POST /api/v1/projects/1/blocks/port_check';
  const NOTE = 'Reads the text as it is.';
  const fetchB = buildBlock({ key: 'acme/fetch@1', label: 'Fetch rows', ports: { in: {}, out: { rows: TEXT } } });
  const sendB = buildBlock({ key: 'acme/send@1', label: 'Send row', ports: { in: { row: TEXT }, out: {} } });
  const countB = buildBlock({
    key: 'acme/count@1',
    label: 'Count',
    ports: { in: { n: 'aixle/number@1' }, out: { total: 'aixle/number@1' } },
  });
  const flow = buildCompositeBlock({ ports: { in: { invoice: TEXT }, out: { sent: TEXT } } });
  const blocks = [fetchB, sendB, countB, flow];
  const dataNodes = blocks.map((b) =>
    buildNode({
      id: `block:${b.key}`,
      name: b.label,
      category: 'Apps',
      origin: 'project',
      inPorts: b.ports.in as Record<string, string>,
      outPorts: b.ports.out as Record<string, string>,
    }),
  );
  const fetchRows = step(1, 'Fetch rows', {
    kind: 'action',
    kindConfig: { target: 'mcp_tool', block: fetchB.key, arguments: {}, effect: 'read' },
    outputAssetSpecs: [{ name: 'rows.json', assetType: 'file' as const, required: true }],
  });
  const sendRow = step(5, 'Send row', {
    kind: 'action',
    kindConfig: { target: 'mcp_tool', block: sendB.key, arguments: {}, effect: 'send' },
  });

  type Pair = { from: string | null; to: string | null };
  const sameTypeFits = () =>
    answerFetch({
      [ROUTE]: (init?: RequestInit) => ({
        verdicts: (JSON.parse(String(init?.body)).pairs as Pair[]).map((pair) =>
          pair.from === pair.to
            ? { ok: true, reason: null, note: NOTE }
            : { ok: false, reason: 'This input takes a number.', note: null },
        ),
      }),
    });

  const canvas = () => screen.getByRole('region', { name: 'Workflow canvas' });
  const settled = () => waitFor(() => expect(flowViewport(canvas())).not.toEqual({ x: 0, y: 0, zoom: 1 }));
  const near = (x: number, y: number) => ({ x: expect.closeTo(x, 0), y: expect.closeTo(y, 0) });

  // jsdom has no hit testing: the pane is what the test says is under the pointer, so React Flow finds no node there.
  // The flow gets its browser box too: in a 0x0 box every point is past the edge, and React Flow pans towards it.
  // Returns the flow position under the drop point.
  async function dropOnPane(from: string, client: { x: number; y: number }) {
    await settled();
    const flowBox = canvas().querySelector('.react-flow') as HTMLElement;
    vi.spyOn(flowBox, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 1200, 600));
    const pane = flowPane(canvas());
    const point = { clientX: client.x, clientY: client.y };
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => pane });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [pane] });
    fireEvent.mouseDown(await screen.findByTestId(from), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, point);
    fireEvent.mouseUp(document, point);
    const { x, y, zoom } = flowViewport(canvas());
    return { x: (client.x - x) / zoom, y: (client.y - y) / zoom };
  }
  const positionOf = (name: string) => {
    const [x, y] = (draftPosition(name) ?? '').split(',').map(Number);
    return { x, y };
  };

  const draftOf = (spy: ReturnType<typeof vi.fn>, initial: Step[]) =>
    (spy.mock.calls as [(steps: Step[]) => Step[]][]).reduce((acc, [update]) => update(acc), initial);
  const added = (draft: Step[], name: string) => draft.filter((s) => s.name === name && s.id < 0);

  it('opens the typed search when a port wire is dropped on the pane', async () => {
    sameTypeFits();
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        onInsertComposite={vi.fn()}
      />,
    );

    await dropOnPane('handle:1:out:rows', { x: 950, y: 480 });

    expect(await screen.findByText('Connect from Fetch rows: rows (text)')).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole('status')).toHaveTextContent('2 nodes fit'));
    expect(screen.getAllByRole('option')).toHaveLength(2);
    expect(screen.getByRole('option', { name: 'Send row' })).toHaveAccessibleDescription(new RegExp(NOTE));
    expect(screen.getByRole('option', { name: 'Invoice flow' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Count' })).not.toBeInTheDocument();
    expect(screen.queryByRole('option', { name: 'Approval' })).not.toBeInTheDocument();
    expect(screen.getByRole('combobox', { name: 'Search nodes' })).toHaveFocus();
  });

  it('places the picked block at the drop point and binds its input', async () => {
    sameTypeFits();
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    const at = await dropOnPane('handle:1:out:rows', { x: 950, y: 480 });
    await userEvent.click(await screen.findByRole('option', { name: 'Send row' }));

    expect(positionOf('Send row')).toEqual(near(at.x, at.y));
    await waitFor(() => expect(announce).toHaveBeenCalledWith('Send row now reads row from Fetch rows: rows'));
    const [send] = added(draftOf(onStepsChange, [fetchRows]), 'Send row');
    expect(send.kindConfig.arguments).toEqual({ row: '{{output:1:rows.json}}' });
    expect(send.dependsOnStepIds).toEqual([1]);
  });

  it('connects a queued port to the new step once it is in the draft', async () => {
    answerFetch({
      [ROUTE]: (init?: RequestInit) => ({
        verdicts: (JSON.parse(String(init?.body)).pairs as unknown[]).map(() => ({
          ok: true,
          reason: null,
          note: null,
        })),
      }),
    });
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={[sendRow]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        onStepsChange={onStepsChange}
      />,
    );

    await dropOnPane('handle:5:in:row', { x: 100, y: 480 });
    expect(await screen.findByText('Connect to Send row: row (text)')).toBeInTheDocument();
    await userEvent.click(await screen.findByRole('option', { name: 'Fetch rows' }));

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(2));
    const draft = draftOf(onStepsChange, [sendRow]);
    const [fetched] = added(draft, 'Fetch rows');
    const send = draft.find((s) => s.id === 5) as Step;
    expect(send.kindConfig.arguments).toEqual({ row: expect.stringMatching(/:rows\.json\}\}$/) });
    expect(send.dependsOnStepIds).toEqual([fetched.id]);
  });

  it('keeps the new node and shows the refusal when the connection is refused', async () => {
    answerFetch({ [ROUTE]: jsonResponse({ error: 'Down' }, 500) });
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    await dropOnPane('handle:1:out:rows', { x: 950, y: 480 });
    await waitFor(() =>
      expect(screen.getByRole('status')).toHaveTextContent(
        'The type check could not be reached. Every node with a port is shown.',
      ),
    );
    expect(screen.getByRole('option', { name: 'Count' })).toHaveAccessibleDescription(/not checked/);
    await userEvent.click(screen.getByRole('option', { name: 'Send row' }));

    await waitFor(() => expect(announce).toHaveBeenCalledWith('The type check could not be reached. Try again.'));
    expect(await screen.findByRole('group', { name: nodeName('Action', 'Send row') })).toBeInTheDocument();
    const [send] = added(draftOf(onStepsChange, [fetchRows]), 'Send row');
    expect(send.kindConfig.arguments).toEqual({});
    expect(onStepsChange).toHaveBeenCalledTimes(1);
  });

  it('applies each of two quick drops to its own node', async () => {
    sameTypeFits();
    const onStepsChange = vi.fn();
    const onInstallBlock = vi.fn();
    const library: Blocks = {
      ...projectBlocks('ready', [fetchB]),
      companyStatus: 'ready',
      company: [buildCompanyBlock({ key: sendB.key, label: 'Send row', ports: { in: { row: TEXT }, out: {} } })],
      wantSource: vi.fn(),
    };
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        library={library}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        onStepsChange={onStepsChange}
        onInstallBlock={onInstallBlock}
      />,
    );

    const first = await dropOnPane('handle:1:out:rows', { x: 950, y: 100 });
    await userEvent.click(await screen.findByRole('option', { name: 'Send row' }));
    const second = await dropOnPane('handle:1:out:rows', { x: 950, y: 500 });
    await userEvent.click(await screen.findByRole('option', { name: 'Send row' }));
    const inserts = (onInstallBlock.mock.calls as [CompanyBlock, (block: ModuleBlock) => void][]).map(
      ([, insert]) => insert,
    );
    expect(inserts).toHaveLength(2);
    act(() => inserts[0](sendB));
    act(() => inserts[1](sendB));

    await waitFor(() => expect(onStepsChange).toHaveBeenCalledTimes(4));
    const sends = added(draftOf(onStepsChange, [fetchRows]), 'Send row');
    expect(sends.map((s) => s.kindConfig.arguments)).toEqual([
      { row: '{{output:1:rows.json}}' },
      { row: '{{output:1:rows.json}}' },
    ]);
    expect(sends.map((s) => s.canvasPosition)).toEqual([near(first.x, first.y), near(second.x, second.y)]);
  });

  it('feeds a new group from a Start output through its preset', async () => {
    sameTypeFits();
    const onInsertComposite = vi.fn();
    const outputs: StartOutput[] = [{ key: 'webhook.body', type: TEXT, label: 'Webhook body', triggers: ['webhook'] }];
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        startOutputs={outputs}
        onInsertComposite={onInsertComposite}
      />,
    );

    const at = await dropOnPane('handle:start:out:ctx:webhook.body', { x: 950, y: 480 });
    await waitFor(() => expect(screen.getByRole('status')).toHaveTextContent('1 node fits'));
    await userEvent.click(screen.getByRole('option', { name: 'Invoice flow' }));

    expect(onInsertComposite).toHaveBeenCalledWith(
      flow,
      near(at.x, at.y),
      null,
      expect.objectContaining({ preset: { invoice: { context: 'webhook.body' } } }),
    );
  });

  it('opens the typed search anchored to the node from New node from this port…', async () => {
    sameTypeFits();
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        onInsertComposite={vi.fn()}
        selected={1}
      />,
    );
    await settled();
    const node = canvas().querySelector('.react-flow__node[data-id="1"]') as HTMLElement;
    vi.spyOn(node, 'getBoundingClientRect').mockReturnValue(new DOMRect(100, 50, 240, 120));

    await userEvent.click(await screen.findByRole('button', { name: 'Port menu of rows on Fetch rows' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'New node from this port…' }));

    expect(await screen.findByText('Connect from Fetch rows: rows (text)')).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole('status')).toHaveTextContent('2 nodes fit'));
    const input = screen.getByRole('combobox', { name: 'Search nodes' });
    expect(input.closest('.mantine-Paper-root')).toHaveStyle({ left: '340px', top: '50px' });
    await waitFor(() => expect(input).toHaveFocus());
    await userEvent.keyboard('{Enter}');

    const { x, zoom } = flowViewport(canvas());
    await waitFor(() => expect(positionOf('Send row').x).toBeCloseTo((340 - x) / zoom + LAYER_GAP, 0));
  });

  it('anchors the search to the left edge of the node for an in port', async () => {
    sameTypeFits();
    renderPage(
      <Host
        initial={[sendRow]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        selected={5}
      />,
    );
    await settled();
    const node = canvas().querySelector('.react-flow__node[data-id="5"]') as HTMLElement;
    vi.spyOn(node, 'getBoundingClientRect').mockReturnValue(new DOMRect(100, 50, 240, 120));

    await userEvent.click(await screen.findByRole('button', { name: 'Bind row of Send row to…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'New node from this port…' }));

    expect(await screen.findByText('Connect to Send row: row (text)')).toBeInTheDocument();
    const input = screen.getByRole('combobox', { name: 'Search nodes' });
    expect(input.closest('.mantine-Paper-root')).toHaveStyle({ left: '100px', top: '50px' });
    await userEvent.click(await screen.findByRole('option', { name: 'Fetch rows' }));

    const { x, zoom } = flowViewport(canvas());
    await waitFor(() => expect(positionOf('Fetch rows').x).toBeCloseTo((100 - x) / zoom - NODE_WIDTH - LAYER_GAP, 0));
  });

  it('returns focus to the port menu when the search from New node from this port… is closed with Escape', async () => {
    sameTypeFits();
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        selected={1}
      />,
    );
    await settled();

    await userEvent.click(await screen.findByRole('button', { name: 'Port menu of rows on Fetch rows' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'New node from this port…' }));
    await waitFor(() => expect(screen.getByRole('combobox', { name: 'Search nodes' })).toHaveFocus());
    await userEvent.keyboard('{Escape}');

    await waitFor(() => expect(screen.getByRole('button', { name: 'Port menu of rows on Fetch rows' })).toHaveFocus());
  });

  it('offers the port menu of a block added from the search at once', async () => {
    sameTypeFits();
    renderPage(
      <Host
        initial={[sendRow]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
      />,
    );
    await settled();

    await userEvent.click(screen.getByRole('button', { name: 'Search nodes' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Fetch rows' }));

    expect(screen.getByRole('group', { name: nodeName('Action', 'Fetch rows') })).toHaveClass('selected');
    expect(screen.getByRole('button', { name: 'Port menu of rows on Fetch rows' })).toBeInTheDocument();
  });

  it('opens no search when a wire is released over a node rather than the empty canvas', async () => {
    sameTypeFits();
    renderPage(
      <Host
        initial={[fetchRows, sendRow]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
      />,
    );
    await settled();
    const body = canvas().querySelector('.react-flow__node[data-id="5"]') as HTMLElement;
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => body });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [body] });

    fireEvent.mouseDown(await screen.findByTestId('handle:1:out:rows'), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, { clientX: 600, clientY: 300 });
    fireEvent.mouseUp(document, { clientX: 600, clientY: 300 });

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
  });

  it('announces the binding of a group filled from its preset', async () => {
    sameTypeFits();
    const announce = vi.fn();
    const B = '33333333-3333-4333-8333-333333333333';
    const outputs: StartOutput[] = [{ key: 'webhook.body', type: TEXT, label: 'Webhook body', triggers: ['webhook'] }];
    renderPage(
      <Host
        initial={[fetchRows]}
        blocks={blocks}
        dataNodes={dataNodes}
        projectId={1}
        actionsEnabled
        blocksStatus="ready"
        startOutputs={outputs}
        announce={announce}
        onInsertComposite={vi.fn()}
        expandComposite={() => {
          const portBindings = { invoice: { context: 'webhook.body' } };
          return [
            step(-10, 'Summarise', { composite: { ref: flow.key, instance: B, node: 'summarise' }, portBindings }),
            step(-11, 'Send invoice', {
              composite: { ref: flow.key, instance: B, node: 'send_invoice' },
              portBindings,
              dependsOnStepIds: [-10],
            }),
          ];
        }}
      />,
    );

    await dropOnPane('handle:start:out:ctx:webhook.body', { x: 950, y: 480 });
    await waitFor(() => expect(screen.getByRole('status')).toHaveTextContent('1 node fits'));
    await userEvent.click(screen.getByRole('option', { name: 'Invoice flow' }));

    await waitFor(() =>
      expect(announce).toHaveBeenCalledWith('Invoice flow now reads invoice from Start: Webhook body'),
    );
  });

  it('runs a node picked from a plain out handle after that step', async () => {
    renderPage(<Host initial={editable} />);

    const at = await dropOnPane('handle:4:out', { x: 950, y: 520 });
    expect(screen.queryByRole('button', { name: 'Show all nodes' })).not.toBeInTheDocument();
    await userEvent.click(await screen.findByRole('option', { name: 'Approval' }));

    expect(await screen.findByRole('group', { name: nodeName('Approval', 'Approval 5', 'Extra') })).toBeInTheDocument();
    expect(positionOf('Approval 5')).toEqual(near(at.x, at.y));
  });

  it('runs the step a plain in handle was dragged from after the node picked for it', async () => {
    const announce = vi.fn();
    renderPage(<Host initial={editable} announce={announce} />);

    await dropOnPane('handle:4:in', { x: 100, y: 520 });
    await userEvent.click(await screen.findByRole('option', { name: 'Approval' }));

    expect(await screen.findByRole('group', { name: nodeName('Session', 'Extra', 'Approval 5') })).toBeInTheDocument();
    expect(announce).toHaveBeenCalledWith('Extra now runs after Approval 5');
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas inline settings', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const applied = (spy: ReturnType<typeof vi.fn>, initial: Step[]) =>
    (spy.mock.calls as [(steps: Step[]) => Step[]][]).reduce((acc, [updater]) => updater(acc), initial);
  const expiresAfter = () => screen.queryByRole('textbox', { name: 'Expires after (hours) of Approve spec' });

  it('edits an approval timeout on the selected node and writes the draft', async () => {
    const onStepsChange = vi.fn();
    renderPage(<Host initial={editable} selected={2} onStepsChange={onStepsChange} />);

    const hours = await screen.findByRole('textbox', { name: 'Expires after (hours) of Approve spec' });
    expect(hours).toHaveValue('2');
    await userEvent.clear(hours);
    await userEvent.type(hours, '5');

    expect(applied(onStepsChange, editable).find((s) => s.id === 2)?.kindConfig).toEqual({
      timeoutSeconds: 5 * 3600,
      onTimeout: 'skip',
    });
  });

  it('shows inline settings on hover and hides them when not selected or hovered', async () => {
    const onSelect = vi.fn();
    renderPage(<Host initial={editable} onSelect={onSelect} />);
    const node = screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') });

    expect(expiresAfter()).not.toBeInTheDocument();
    await userEvent.hover(within(node).getByText('Approve spec'));
    await userEvent.click(await screen.findByRole('textbox', { name: 'Expires after (hours) of Approve spec' }));
    expect(within(node).getByRole('button', { name: 'Reviewers of Approve spec: No reviewers' })).toBeInTheDocument();
    expect(onSelect).not.toHaveBeenCalled();

    await userEvent.unhover(within(node).getByText('Approve spec'));
    expect(expiresAfter()).toHaveFocus();
    act(() => screen.getByRole('button', { name: 'Elsewhere' }).focus());
    expect(expiresAfter()).not.toBeInTheDocument();
  });

  it('shows no inline settings on a read-only canvas', async () => {
    renderPage(<Host initial={editable} readOnly selected={2} />);
    const node = screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') });

    await userEvent.hover(within(node).getByText('Approve spec'));

    expect(expiresAfter()).not.toBeInTheDocument();
    expect(within(node).getByText('Times out after 2 h, then skips')).toBeInTheDocument();
  });

  it('hides inline settings and the summary below zoom 0.6', async () => {
    const writer = block('write', { in: { topic: 'aixle/string@1' }, out: {} });
    const draft = [...editable, { ...draftBlockStep(editable, writer), id: 9, position: 9, name: 'Write' }];
    renderPage(<Host initial={draft} blocks={[writer]} selected={2} />);
    const canvas = screen.getByRole('region', { name: 'Workflow canvas' });
    await screen.findByRole('textbox', { name: 'Expires after (hours) of Approve spec' });

    for (let i = 0; i < 20 && flowViewport(canvas).zoom >= 0.6; i++)
      await userEvent.click(screen.getByRole('button', { name: 'Zoom Out' }));

    expect(flowViewport(canvas).zoom).toBeLessThan(0.6);
    expect(expiresAfter()).not.toBeInTheDocument();
    expect(screen.queryByText('Times out after 2 h, then skips')).not.toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Input topic, type aixle/string@1' })).toBeInTheDocument();
  });

  it('names the reviewers on the node and opens the panel from them', async () => {
    const reviewed = editable.map((s) =>
      s.id === 2 ? { ...s, kindConfig: { ...s.kindConfig, reviewers: [{ type: 'team' as const, id: 2 }] } } : s,
    );
    const onSelect = vi.fn();
    renderPage(
      <Host
        initial={reviewed}
        onSelect={onSelect}
        reviewerOptions={{ users: [], teams: [{ id: 2, name: 'Legal' }] }}
      />,
    );
    const node = screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') });

    await userEvent.hover(within(node).getByText('Approve spec'));
    const reviewers = await within(node).findByRole('button', { name: 'Reviewers of Approve spec: Team: Legal' });
    expect(reviewers).toHaveTextContent(/^Reviewers: Team: Legal$/);
    await userEvent.click(reviewers);

    expect(onSelect).toHaveBeenCalledWith(2);
  });

  it('opens the panel from the transform expression line', async () => {
    const expression = `sum(rows[].amount) + ${'x'.repeat(80)}\nmore`;
    const shape = step(7, 'Shape', { kind: 'action', kindConfig: { target: 'transform', expression, arguments: {} } });
    const onSelect = vi.fn();
    const onStepsChange = vi.fn();
    renderPage(<Host initial={[shape]} onSelect={onSelect} onStepsChange={onStepsChange} />);
    const node = screen.getByRole('group', { name: nodeName('Action', 'Shape') });

    await userEvent.hover(within(node).getByText('Shape'));
    const line = await within(node).findByRole('button', { name: /^Expression of Shape: / });
    expect(line).toHaveTextContent(/^sum\(rows\[\]\.amount\) \+ x+…$/);
    expect(line.textContent).toHaveLength(60);
    await userEvent.click(line);
    expect(onSelect).toHaveBeenCalledWith(7);

    await userEvent.click(screen.getByRole('radio', { name: 'Text' }));
    expect(applied(onStepsChange, [shape])[0]).toMatchObject({
      kindConfig: { outputFormat: 'text', outputName: 'result.txt' },
      outputAssetSpecs: [{ name: 'result.txt' }],
    });
  });

  it('does not open the search, delete or move the node while typing in an inline field', async () => {
    const onRequestDelete = vi.fn();
    renderPage(<Host initial={editable} selected={2} onRequestDelete={onRequestDelete} />);

    const hours = await screen.findByRole('textbox', { name: 'Expires after (hours) of Approve spec' });
    await userEvent.click(hours);
    await userEvent.keyboard('/ {Backspace}{ArrowRight}');
    expect(hours).toHaveFocus();
    act(() => screen.getByRole('button', { name: 'Reviewers of Approve spec: No reviewers' }).focus());
    await userEvent.keyboard('/ {Backspace}{ArrowRight}');

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
    expect(onRequestDelete).not.toHaveBeenCalled();
    expect(draftPosition('Approve spec')).toBe('auto');
  });
});

describe('Projects/Workflows/canvas/WorkflowCanvas literal widgets', () => {
  let restoreResizeObserver: () => void;
  beforeEach(() => {
    restoreResizeObserver = reportResizes();
  });
  afterEach(() => restoreResizeObserver());

  const applied = (spy: ReturnType<typeof vi.fn>, initial: Step[]) =>
    (spy.mock.calls as [(steps: Step[]) => Step[]][]).reduce((acc, [updater]) => updater(acc), initial);
  const reader = buildBlock({
    key: 'acme/read@1',
    label: 'Reader',
    ports: { in: {}, out: { topic: 'aixle/string@1' } },
  });
  const writer = buildBlock({
    key: 'acme/write@1',
    label: 'Writer',
    ports: { in: { topic: 'aixle/string@1', urgent: 'aixle/boolean@1', payload: 'aixle/record@1' }, out: {} },
  });
  const wrapped = block('wrapped', { in: { topic: 'aixle/string@1' }, out: {} });
  const blocks = [reader, writer, wrapped];
  const readStep: Step = {
    ...draftBlockStep([], reader),
    id: 1,
    position: 1,
    name: 'Read',
    outputAssetSpecs: [{ name: 'topic.json', assetType: 'file', required: true }],
  };
  const writeStep = (args: Record<string, unknown> = {}): Step => {
    const base = draftBlockStep([], writer);
    return { ...base, id: 2, position: 2, name: 'Write', kindConfig: { ...base.kindConfig, arguments: args } };
  };
  const argumentsOf = (spy: ReturnType<typeof vi.fn>, initial: Step[]) =>
    applied(spy, initial).find((s) => s.id === 2)?.kindConfig.arguments;
  const topicField = () => screen.queryByRole('textbox', { name: 'Value for topic of Write' });

  it('stores a typed text value on an unconnected block input', async () => {
    const onStepsChange = vi.fn();
    const draft = [readStep, writeStep()];
    renderPage(<Host initial={draft} blocks={blocks} selected={2} onStepsChange={onStepsChange} />);

    await userEvent.type(await screen.findByRole('textbox', { name: 'Value for topic of Write' }), '  Acme {Enter}');

    expect(argumentsOf(onStepsChange, draft)).toEqual({ topic: 'Acme' });
    expect(onStepsChange).toHaveBeenCalledTimes(1);
  });

  it('shows a switch for a yes/no input and stores true', async () => {
    const onStepsChange = vi.fn();
    const draft = [readStep, writeStep({ topic: 'Acme' })];
    renderPage(<Host initial={draft} blocks={blocks} selected={2} onStepsChange={onStepsChange} />);

    await userEvent.click(await screen.findByRole('switch', { name: 'Value for urgent of Write' }));

    expect(argumentsOf(onStepsChange, draft)).toEqual({ topic: 'Acme', urgent: true });
    expect(screen.getByRole('switch', { name: 'Value for urgent of Write' })).toBeChecked();
  });

  it('says Connect or set in panel for a record input', async () => {
    renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} selected={2} />);
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });

    expect(await within(node).findByText('Connect or set in panel')).toBeInTheDocument();
    expect(within(node).queryByRole('textbox', { name: 'Value for payload of Write' })).not.toBeInTheDocument();
  });

  it('shows the widgets only on a selected or hovered node, and never on a read-only canvas', async () => {
    const view = renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} />);
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });

    expect(topicField()).not.toBeInTheDocument();
    expect(within(node).getByText('Writer')).toBeInTheDocument();
    await userEvent.hover(within(node).getByText('Write'));
    expect(topicField()).toBeInTheDocument();
    expect(within(node).queryByText('Writer')).not.toBeInTheDocument();
    await userEvent.unhover(within(node).getByText('Write'));
    expect(topicField()).not.toBeInTheDocument();
    view.unmount();

    renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} selected={2} readOnly />);
    expect(screen.getByRole('group', { name: 'Input topic, type aixle/string@1' })).toBeInTheDocument();
    expect(topicField()).not.toBeInTheDocument();
  });

  it('hides the widget once the input is connected', async () => {
    const onStepsChange = vi.fn();
    const draft = [readStep, writeStep()];
    renderPage(<Host initial={draft} blocks={blocks} selected={2} onStepsChange={onStepsChange} />);
    expect(await screen.findByRole('textbox', { name: 'Value for topic of Write' })).toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Bind topic of Write to…' }));
    await userEvent.click(await screen.findByRole('menuitem', { name: 'Read: topic (aixle/string@1)' }));

    expect(argumentsOf(onStepsChange, draft)).toEqual({ topic: '{{output:1:topic.json}}' });
    expect(topicField()).not.toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Input topic, type aixle/string@1, bound' })).toBeInTheDocument();
  });

  it('does not overwrite a binding made while the field was open', async () => {
    const onStepsChange = vi.fn();
    const draft = [readStep, writeStep()];
    renderPage(<Host initial={draft} blocks={blocks} selected={2} onStepsChange={onStepsChange} />);
    const field = await screen.findByRole('textbox', { name: 'Value for topic of Write' });
    await userEvent.type(field, 'Draft');

    fireEvent.click(screen.getByRole('button', { name: 'Bind topic of Write to…' }));
    fireEvent.click(await screen.findByRole('menuitem', { name: 'Read: topic (aixle/string@1)' }));
    fireEvent.blur(field);

    expect(argumentsOf(onStepsChange, draft)).toEqual({ topic: '{{output:1:topic.json}}' });
    expect(topicField()).not.toBeInTheDocument();
  });

  it('shows no widget for an argument that reads any output', async () => {
    renderPage(
      <Host initial={[readStep, writeStep({ topic: 'From {{output:1:notes.md}}' })]} blocks={blocks} selected={2} />,
    );

    expect(await screen.findByRole('switch', { name: 'Value for urgent of Write' })).toBeInTheDocument();
    expect(topicField()).not.toBeInTheDocument();
  });

  it('shows no widget for an argument that reads a run input or the context', async () => {
    renderPage(
      <Host
        initial={[
          readStep,
          writeStep({ topic: '{{context:input.topic}}', urgent: '{{context:webhook.payload.urgent}}' }),
        ]}
        blocks={blocks}
        selected={2}
      />,
    );
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });

    expect(await within(node).findAllByText('Connect or set in panel')).toHaveLength(3);
    expect(topicField()).not.toBeInTheDocument();
    expect(screen.queryByRole('switch', { name: 'Value for urgent of Write' })).not.toBeInTheDocument();
  });

  it('leaves an argument longer than a typed value may be to the panel', async () => {
    const onStepsChange = vi.fn();
    renderPage(
      <Host
        initial={[readStep, writeStep({ topic: 'a'.repeat(5000) })]}
        blocks={blocks}
        selected={2}
        onStepsChange={onStepsChange}
      />,
    );
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });

    expect(await within(node).findAllByText('Connect or set in panel')).toHaveLength(2);
    expect(topicField()).not.toBeInTheDocument();
    expect(onStepsChange).not.toHaveBeenCalled();
  });

  it('keeps typing into an argument at the cap within 4096 bytes', async () => {
    const onStepsChange = vi.fn();
    const draft = [readStep, writeStep({ topic: 'a'.repeat(4095) })];
    renderPage(<Host initial={draft} blocks={blocks} selected={2} onStepsChange={onStepsChange} />);

    await userEvent.type(await screen.findByRole('textbox', { name: 'Value for topic of Write' }), 'bcd{Enter}');

    expect(argumentsOf(onStepsChange, draft)).toEqual({ topic: `${'a'.repeat(4095)}b` });
  });

  it('stores a typed value when the canvas zooms out before the field is left', async () => {
    const onStepsChange = vi.fn();
    const draft = [readStep, writeStep()];
    renderPage(<Host initial={draft} blocks={blocks} selected={2} onStepsChange={onStepsChange} />);
    const canvas = screen.getByRole('region', { name: 'Workflow canvas' });
    await userEvent.type(await screen.findByRole('textbox', { name: 'Value for topic of Write' }), 'Draft');

    for (let i = 0; i < 20 && flowViewport(canvas).zoom >= 0.6; i++)
      fireEvent.click(screen.getByRole('button', { name: 'Zoom Out' }));

    expect(topicField()).not.toBeInTheDocument();
    expect(argumentsOf(onStepsChange, draft)).toEqual({ topic: 'Draft' });
  });

  it('keeps the wheel inside a field from zooming the canvas', async () => {
    renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} selected={2} />);
    const canvas = screen.getByRole('region', { name: 'Workflow canvas' });
    const field = await screen.findByRole('textbox', { name: 'Value for topic of Write' });
    await waitFor(() => expect(flowViewport(canvas)).not.toEqual({ x: 0, y: 0, zoom: 1 }));
    const before = flowViewport(canvas);

    fireEvent.wheel(field, { deltaY: 200 });
    expect(flowViewport(canvas)).toEqual(before);

    fireEvent.wheel(screen.getByText('Read', { selector: 'div' }), { deltaY: 200 });
    await waitFor(() => expect(flowViewport(canvas)).not.toEqual(before));
  });

  it('lets the fields go once the pointer leaves after the focused one was removed', async () => {
    renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} selected={2} />);
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });
    await userEvent.type(await screen.findByRole('textbox', { name: 'Value for topic of Write' }), 'Draft');

    fireEvent.click(screen.getByRole('button', { name: 'Bind topic of Write to…' }));
    fireEvent.click(await screen.findByRole('menuitem', { name: 'Read: topic (aixle/string@1)' }));
    fireEvent.click(screen.getByRole('button', { name: 'Select Draft spec' }));
    await userEvent.hover(within(node).getByText('Write'));
    await userEvent.unhover(within(node).getByText('Write'));

    expect(screen.queryByRole('switch', { name: 'Value for urgent of Write' })).not.toBeInTheDocument();
  });

  it('does not open the search, delete the node or select it while typing a value', async () => {
    const onRequestDelete = vi.fn();
    const onSelect = vi.fn();
    renderPage(
      <Host initial={[readStep, writeStep()]} blocks={blocks} onRequestDelete={onRequestDelete} onSelect={onSelect} />,
    );
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });
    await userEvent.hover(within(node).getByText('Write'));

    await userEvent.click(screen.getByRole('textbox', { name: 'Value for topic of Write' }));
    await userEvent.keyboard('/ {Backspace}{ArrowRight}');
    act(() => screen.getByRole('switch', { name: 'Value for urgent of Write' }).focus());
    await userEvent.keyboard('/{Backspace}{Delete}{ArrowRight}');

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
    expect(onRequestDelete).not.toHaveBeenCalled();
    expect(onSelect).not.toHaveBeenCalled();
    expect(draftPosition('Write')).toBe('auto');
  });

  it("keeps a node's fields hidden while a wire is dragged over it", async () => {
    renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} />);
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });
    Object.defineProperty(document, 'elementFromPoint', { configurable: true, value: () => node });
    Object.defineProperty(document, 'elementsFromPoint', { configurable: true, value: () => [node] });

    fireEvent.mouseDown(await screen.findByTestId('handle:1:out:topic'), { button: 0, clientX: 1, clientY: 1 });
    fireEvent.mouseMove(document, { clientX: 50, clientY: 50 });
    fireEvent.pointerOver(within(node).getByText('Write'));
    expect(topicField()).not.toBeInTheDocument();

    fireEvent.mouseUp(document, { clientX: 50, clientY: 50 });
    await userEvent.keyboard('{Escape}');
    fireEvent.pointerOver(within(node).getByText('Write'));
    expect(await screen.findByRole('textbox', { name: 'Value for topic of Write' })).toBeInTheDocument();
  });

  it("does not open a node's fields while the pointer rests on one of its handles", async () => {
    renderPage(<Host initial={[readStep, writeStep()]} blocks={blocks} />);
    const node = screen.getByRole('group', { name: nodeName('Action', 'Write') });

    fireEvent.pointerOver(await screen.findByTestId('handle:2:in:topic'));
    expect(topicField()).not.toBeInTheDocument();

    fireEvent.pointerOver(within(node).getByText('Write'));
    expect(topicField()).toBeInTheDocument();
  });

  it('hides the summary line while the inline fields show', async () => {
    renderPage(<Host initial={editable} />);
    const node = screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') });
    expect(within(node).getByText('Times out after 2 h, then skips')).toBeInTheDocument();

    await userEvent.hover(within(node).getByText('Approve spec'));

    expect(within(node).getByRole('textbox', { name: 'Expires after (hours) of Approve spec' })).toBeInTheDocument();
    expect(within(node).queryByText('Times out after 2 h, then skips')).not.toBeInTheDocument();
  });

  it('does not keep the fields after a focused one went with the zoom', async () => {
    renderPage(<Host initial={editable} />);
    const canvas = screen.getByRole('region', { name: 'Workflow canvas' });
    const node = screen.getByRole('group', { name: nodeName('Approval', 'Approve spec', 'Draft spec') });
    await userEvent.hover(within(node).getByText('Approve spec'));
    act(() => screen.getByRole('textbox', { name: 'Expires after (hours) of Approve spec' }).focus());
    await userEvent.unhover(within(node).getByText('Approve spec'));

    for (let i = 0; i < 20 && flowViewport(canvas).zoom >= 0.6; i++)
      fireEvent.click(screen.getByRole('button', { name: 'Zoom Out' }));
    for (let i = 0; i < 20 && flowViewport(canvas).zoom < 0.6; i++)
      fireEvent.click(screen.getByRole('button', { name: 'Zoom In' }));

    expect(flowViewport(canvas).zoom).toBeGreaterThanOrEqual(0.6);
    expect(screen.queryByRole('textbox', { name: 'Expires after (hours) of Approve spec' })).not.toBeInTheDocument();
  });

  const A = '11111111-1111-4111-8111-111111111111';
  const base = buildCompositeBlock();
  const invoice = base.composite?.ports.in.invoice;
  const flow = buildCompositeBlock(
    { ports: { in: { invoice: 'aixle/number@1' }, out: { sent: 'string' } } },
    invoice && base.composite
      ? { ports: { ...base.composite.ports, in: { invoice: { ...invoice, type: 'aixle/number@1' } } } }
      : {},
  );
  const groupOf = (portBindings: Step['portBindings']) => [
    step(2, 'Summarise', { composite: { ref: flow.key, instance: A, node: 'summarise' }, portBindings }),
    step(3, 'Send', {
      composite: { ref: flow.key, instance: A, node: 'send_invoice' },
      portBindings,
      dependsOnStepIds: [2],
    }),
  ];
  const groupField = () => screen.queryByRole('textbox', { name: 'Value for invoice of Invoice flow' });

  it('stores a group input literal as text through the stored binding path', async () => {
    const onStepsChange = vi.fn();
    const announce = vi.fn();
    const draft = groupOf({});
    renderPage(
      <Host
        initial={draft}
        blocks={[flow]}
        projectId={1}
        actionsEnabled
        onStepsChange={onStepsChange}
        announce={announce}
      />,
    );

    expect(groupField()).not.toBeInTheDocument();
    await userEvent.hover(screen.getByText('Invoice flow', { selector: 'div' }));
    await userEvent.type(
      await screen.findByRole('textbox', { name: 'Value for invoice of Invoice flow' }),
      '12{Enter}',
    );

    expect(applied(onStepsChange, draft).map((s) => s.portBindings)).toEqual([
      { invoice: { literal: '12' } },
      { invoice: { literal: '12' } },
    ]);
    expect(announce).toHaveBeenCalledWith('Invoice flow now reads invoice as the value you typed');
    expect(groupField()).toHaveValue('12');

    await userEvent.clear(groupField() as HTMLElement);
    await userEvent.keyboard('{Enter}');
    expect(applied(onStepsChange, draft).map((s) => s.portBindings)).toEqual([{}, {}]);
  });

  it('stores a typed group value when its field closes before it is left', async () => {
    const onStepsChange = vi.fn();
    const draft = groupOf({});
    renderPage(<Host initial={draft} blocks={[flow]} projectId={1} actionsEnabled onStepsChange={onStepsChange} />);
    const canvas = screen.getByRole('region', { name: 'Workflow canvas' });

    await userEvent.hover(screen.getByText('Invoice flow', { selector: 'div' }));
    await userEvent.type(await screen.findByRole('textbox', { name: 'Value for invoice of Invoice flow' }), '12');
    for (let i = 0; i < 20 && flowViewport(canvas).zoom >= 0.6; i++)
      fireEvent.click(screen.getByRole('button', { name: 'Zoom Out' }));

    expect(groupField()).not.toBeInTheDocument();
    expect(applied(onStepsChange, draft).map((s) => s.portBindings)).toEqual([
      { invoice: { literal: '12' } },
      { invoice: { literal: '12' } },
    ]);
  });

  it("points a group's record input to the input's menu", async () => {
    const record = buildCompositeBlock(
      { ports: { in: { invoice: 'aixle/record@1' }, out: { sent: 'string' } } },
      invoice && base.composite
        ? { ports: { ...base.composite.ports, in: { invoice: { ...invoice, type: 'aixle/record@1' } } } }
        : {},
    );
    renderPage(<Host initial={groupOf({})} blocks={[record]} projectId={1} actionsEnabled />);

    await userEvent.hover(screen.getByText('Invoice flow', { selector: 'div' }));

    expect(await screen.findByText("Connect or set from the input's menu")).toBeInTheDocument();
    expect(screen.queryByText('Connect or set in panel')).not.toBeInTheDocument();
  });

  it('shows no widget for a legacy group or a Wrapper action', async () => {
    const wrapStep: Step = { ...draftBlockStep([], wrapped), id: 9, position: 9, name: 'Wrap' };
    renderPage(
      <Host
        initial={[...groupOf(null), wrapStep]}
        blocks={[flow, wrapped]}
        projectId={1}
        actionsEnabled
        selected={9}
      />,
    );

    await userEvent.hover(screen.getByText('Invoice flow', { selector: 'div' }));

    expect(screen.getByRole('group', { name: 'Input topic, type aixle/string@1' })).toBeInTheDocument();
    expect(screen.queryByRole('textbox', { name: 'Value for topic of Wrap' })).not.toBeInTheDocument();
    expect(groupField()).not.toBeInTheDocument();
    expect(screen.queryByText('Connect or set in panel')).not.toBeInTheDocument();
  });

  it('shows no widget on a block step inside a legacy group', async () => {
    const legacyWriter = {
      ...writeStep(),
      id: 3,
      composite: { ref: flow.key, instance: A, node: 'send_invoice' },
      portBindings: null,
    };
    renderPage(
      <Host
        initial={[{ ...groupOf(null)[0], portBindings: null }, legacyWriter]}
        blocks={[flow, writer]}
        projectId={1}
        actionsEnabled
        selected={3}
      />,
    );

    expect(screen.getByRole('button', { name: 'Collapse Invoice flow' })).toBeInTheDocument();
    expect(await screen.findByRole('group', { name: 'Input topic, type aixle/string@1' })).toBeInTheDocument();
    expect(topicField()).not.toBeInTheDocument();
  });

  it('shows no widget for a group input bound to an output', async () => {
    renderPage(
      <Host
        initial={[readStep, ...groupOf({ invoice: { output: { step: 1, file: 'topic.json' } } })]}
        blocks={[reader, flow]}
        projectId={1}
        actionsEnabled
      />,
    );
    await userEvent.hover(screen.getByText('Invoice flow', { selector: 'div' }));
    expect(groupField()).not.toBeInTheDocument();
  });
});
