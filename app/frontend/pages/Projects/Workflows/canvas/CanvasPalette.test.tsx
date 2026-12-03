import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import type { ModuleBlock, Node } from '@/types/generated';
import { buildCompositeBlock } from 'test/factories/moduleBlock';
import { cleanup, renderPage, screen, userEvent, within } from 'test/renderPage';

import { groupByCategory, type LibraryEntry, libraryEntries } from '../nodeSearch/nodeLibrary';
import { projectBlocks } from '../useBlocks';

import { CanvasPalette } from './CanvasPalette';

const block = (key: string, patch: Partial<ModuleBlock> = {}): ModuleBlock => ({
  key,
  label: key,
  executor: 'action',
  config: {},
  origin: 'web',
  reviewState: 'reviewed',
  status: 'valid',
  reason: null,
  unresolved: false,
  effect: 'write',
  description: null,
  composite: null,
  source: 'project',
  version: 1,
  fromPackage: null,
  available: true,
  unavailableReason: null,
  outputFile: null,
  ports: { in: {}, out: {} },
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
  ...patch,
});

const ready = (blocks: ModuleBlock[]) => projectBlocks('ready', blocks);

const node = (id: string, name: string, category: Node['category']): Node => ({
  id,
  name,
  category,
  origin: 'core',
  inPorts: {},
  outPorts: {},
  settings: {},
  effect: 'read',
  connection: null,
});

interface ShowOptions extends Partial<Parameters<typeof CanvasPalette>[0]> {
  dataNodes?: Node[];
  logicEnabled?: boolean;
}

function show({ dataNodes = [], logicEnabled = false, ...overrides }: ShowOptions = {}) {
  const actionsEnabled = overrides.actionsEnabled ?? true;
  const props = {
    actionsEnabled,
    blocks: ready([]),
    onWantBlocks: vi.fn(),
    entries: libraryEntries({
      nodes: dataNodes,
      blocks: [],
      company: [],
      actionsEnabled,
      logicEnabled,
      canInsertComposites: false,
    }),
    onPick: vi.fn(),
    onSearch: vi.fn(),
    onAddBlock: vi.fn(),
    onInstallBlock: vi.fn(),
    projectId: 7,
    readOnly: false,
    ...overrides,
  };
  renderPage(<CanvasPalette {...props} />);
  return props;
}

const picked = (props: { onPick: (entry: LibraryEntry) => void }) =>
  vi.mocked(props.onPick).mock.calls.map(([entry]) => entry.pick);

describe('Projects/Workflows/canvas/CanvasPalette', () => {
  it('lists Condition under Logic only with the flag', async () => {
    const dataNodes = [
      node('action:condition', 'Condition', 'Logic'),
      node('action:transform', 'Transform data', 'Data'),
    ];
    show({ dataNodes });
    expect(screen.queryByRole('list', { name: 'Logic' })).not.toBeInTheDocument();
    expect(screen.getByRole('list', { name: 'Data' })).not.toHaveTextContent('Condition');
    cleanup();

    const on = show({ dataNodes, logicEnabled: true });
    await userEvent.click(
      within(screen.getByRole('list', { name: 'Logic' })).getByRole('button', { name: 'Condition' }),
    );
    expect(picked(on)).toEqual([{ kind: 'data', target: 'condition' }]);
    expect(screen.getByRole('list', { name: 'Data' })).not.toHaveTextContent('Condition');
  });

  it('lists Run a workflow under Logic and adds a step of that kind', async () => {
    const dataNodes = [
      node('action:condition', 'Condition', 'Logic'),
      node('step:run_workflow', 'Run a workflow', 'Logic'),
    ];
    show({ dataNodes });
    expect(screen.queryByRole('button', { name: 'Run a workflow' })).not.toBeInTheDocument();
    cleanup();

    const on = show({ dataNodes, logicEnabled: true });
    expect(screen.getByRole('list', { name: 'Steps' })).not.toHaveTextContent('Run a workflow');
    await userEvent.click(
      within(screen.getByRole('list', { name: 'Logic' })).getByRole('button', { name: 'Run a workflow' }),
    );
    expect(picked(on)).toEqual([{ kind: 'step', step: 'run_workflow' }]);
  });

  it('lists For each item under Logic and adds a For each node', async () => {
    const dataNodes = [
      node('step:run_workflow', 'Run a workflow', 'Logic'),
      node('step:for_each', 'For each item', 'Logic'),
    ];
    show({ dataNodes });
    expect(screen.queryByRole('button', { name: 'For each item' })).not.toBeInTheDocument();
    cleanup();

    const on = show({ dataNodes, logicEnabled: true });
    await userEvent.click(
      within(screen.getByRole('list', { name: 'Logic' })).getByRole('button', { name: 'For each item' }),
    );
    expect(picked(on)).toEqual([{ kind: 'for_each' }]);
  });

  it('lists the step kinds as buttons, with Action only when action steps are enabled', () => {
    show();
    const steps = screen.getByRole('list', { name: 'Steps' });
    expect(
      within(steps)
        .getAllByRole('button')
        .map((b) => b.textContent),
    ).toEqual(['Session', 'Approval', 'Wait', 'Action']);
  });

  it('has no Action entry and no Blocks section without the flag, and never asks for blocks', () => {
    const props = show({ actionsEnabled: false });

    expect(screen.queryByRole('button', { name: 'Action' })).not.toBeInTheDocument();
    expect(screen.queryByRole('tab', { name: 'This project' })).not.toBeInTheDocument();
    expect(screen.queryByRole('textbox', { name: 'Search blocks' })).not.toBeInTheDocument();
    expect(props.onWantBlocks).not.toHaveBeenCalled();
  });

  it('asks for the blocks when it opens and lists only valid action blocks, with their effect', () => {
    const props = show({
      blocks: ready([
        block('File a bug', { effect: 'send' }),
        block('Broken', { status: 'invalid', target: null }),
        block('Ask someone', { executor: 'agent', target: null }),
      ]),
    });

    expect(props.onWantBlocks).toHaveBeenCalled();
    const list = screen.getByRole('tabpanel');
    expect(within(list).getAllByRole('button')).toHaveLength(1);
    expect(within(list).getByRole('button', { name: 'File a bug Send' })).toBeInTheDocument();
  });

  it('filters blocks by label or description', async () => {
    show({
      blocks: ready([
        block('File a bug', { description: 'Opens an issue in Linear' }),
        block('Send invoice', { description: 'Mails the customer' }),
      ]),
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Search blocks' }), 'linear');
    const list = screen.getByRole('tabpanel');
    expect(
      within(list)
        .getAllByRole('button')
        .map((b) => b.textContent),
    ).toEqual(['File a bug Write']);

    await userEvent.clear(screen.getByRole('textbox', { name: 'Search blocks' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Search blocks' }), 'nothing like it');
    expect(screen.getByText('No block matches.')).toBeInTheDocument();
  });

  it.each([
    ['loading', 'Loading blocks…'],
    ['error', 'The blocks could not be loaded.'],
  ] as const)('says so while the blocks are %s', (status, text) => {
    show({ blocks: projectBlocks(status, []) });
    expect(screen.getByText(text)).toBeInTheDocument();
  });

  it('says when the project has no blocks', () => {
    show();
    expect(screen.getByText('No blocks in this project yet.')).toBeInTheDocument();
  });

  it('shows a block label as text, not markup', () => {
    show({ blocks: ready([block('<b>Bold</b>', { description: '<i>x</i>' })]) });
    expect(screen.getByRole('button', { name: '<b>Bold</b> Write' })).toBeInTheDocument();
  });

  it('reports the kind or block that was activated', async () => {
    const file = block('File a bug');
    const props = show({ blocks: ready([file]) });

    await userEvent.click(screen.getByRole('button', { name: 'Approval' }));
    await userEvent.click(screen.getByRole('button', { name: 'File a bug Write' }));

    expect(picked(props)).toEqual([{ kind: 'step', step: 'approval' }]);
    expect(props.onAddBlock).toHaveBeenCalledWith(file);
  });

  it('lists the same entries the search offers, by category', () => {
    const dataNodes = [
      node('step:approval', 'Approval', 'Review'),
      node('action:transform', 'Transform data', 'Data'),
      node('action:http_request', 'Read a URL', 'Data'),
      node('action:condition', 'Condition', 'Logic'),
      node('step:run_workflow', 'Run a workflow', 'Logic'),
      node('step:for_each', 'For each item', 'Logic'),
    ];
    const props = show({ dataNodes, logicEnabled: true });
    const names = (list: string) =>
      within(screen.getByRole('list', { name: list }))
        .getAllByRole('button')
        .map((b) => b.textContent);
    const offered = (category: string) =>
      groupByCategory(props.entries)
        .find((group) => group.category === category)
        ?.entries.map((entry) => entry.name);

    expect(names('Data')).toEqual(offered('Data'));
    expect(names('Logic')).toEqual(offered('Logic'));
    expect(names('Steps')).toEqual(['Session', 'Approval', 'Wait', 'Action']);
  });

  it('opens the search from the Search nodes button', async () => {
    const props = show();

    await userEvent.click(screen.getByRole('button', { name: 'Search nodes' }));

    expect(props.onSearch).toHaveBeenCalledTimes(1);
  });

  it('collapses and expands', async () => {
    show();

    await userEvent.click(screen.getByRole('button', { name: 'Hide palette' }));
    expect(screen.queryByRole('button', { name: 'Approval' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Show palette' }));
    expect(screen.getByRole('button', { name: 'Approval' })).toBeInTheDocument();
  });

  it('renders nothing while read-only', () => {
    const props = show({ readOnly: true });

    expect(screen.queryByRole('button')).not.toBeInTheDocument();
    expect(props.onWantBlocks).not.toHaveBeenCalled();
  });
});

describe('Projects/Workflows/canvas/CanvasPalette composite blocks', () => {
  const composite = buildCompositeBlock();

  it('lists a composite with a Group badge and inserts it through its own handler', async () => {
    const props = show({
      blocks: ready([block('acme/send@1', { label: 'Send' }), composite]),
      onAddComposite: vi.fn(),
    });

    const entry = screen.getByRole('button', { name: /Invoice flow/ });
    expect(entry).toHaveTextContent('Group');
    expect(screen.getByRole('button', { name: /Send/ })).not.toHaveTextContent('Group');
    await userEvent.click(entry);

    expect(props.onAddComposite).toHaveBeenCalledWith(composite);
    expect(props.onAddBlock).not.toHaveBeenCalled();
  });

  it('does not list a composite that is not valid', () => {
    show({ blocks: ready([buildCompositeBlock({ status: 'invalid' })]), onAddComposite: vi.fn() });

    expect(screen.queryByRole('button', { name: /Invoice flow/ })).not.toBeInTheDocument();
  });

  it('offers no composite without an insert handler', () => {
    show({ blocks: ready([composite]) });

    expect(screen.queryByRole('button', { name: /Invoice flow/ })).not.toBeInTheDocument();
  });

  it('finds a composite by its description', async () => {
    show({
      blocks: ready([buildCompositeBlock({ description: 'Bills a customer' }), block('acme/send@1')]),
      onAddComposite: vi.fn(),
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Search blocks' }), 'customer');

    expect(screen.getByRole('button', { name: /Invoice flow/ })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /acme\/send@1/ })).not.toBeInTheDocument();
  });
});

describe('Projects/Workflows/canvas/CanvasPalette dragging', () => {
  it('lists the blocks as draggable entries', () => {
    show({ blocks: ready([block('fetch@1', { label: 'Fetch' })]) });

    expect(screen.getByRole('button', { name: /Fetch/ }).closest('li')).toHaveAttribute('draggable', 'true');
  });

  it('lists the Data nodes and adds a transform', async () => {
    const props = show({
      dataNodes: [
        node('action:transform', 'Transform data', 'Data'),
        node('action:http_request', 'Read a URL', 'Data'),
        node('step:approval', 'Approval', 'Review'),
      ],
    });

    const data = screen.getByRole('list', { name: 'Data' });
    expect(
      within(data)
        .getAllByRole('button')
        .map((b) => b.textContent),
    ).toEqual(['Transform data', 'Read a URL']);

    await userEvent.click(screen.getByRole('button', { name: 'Transform data' }));
    await userEvent.click(screen.getByRole('button', { name: 'Read a URL' }));

    expect(picked(props)).toEqual([
      { kind: 'data', target: 'transform' },
      { kind: 'data', target: 'http_request' },
    ]);
  });

  it('has no Data section without the flag, or with only non-Data nodes', () => {
    show({ actionsEnabled: false, dataNodes: [node('action:transform', 'Transform data', 'Data')] });
    expect(screen.queryByRole('heading', { name: 'Data' })).not.toBeInTheDocument();
  });

  it('has no Data section when the nodes hold none in the Data category', () => {
    show({ dataNodes: [node('step:approval', 'Approval', 'Review')] });
    expect(screen.queryByRole('heading', { name: 'Data' })).not.toBeInTheDocument();
  });

  it('offers no button for a Data node that is not a known target', () => {
    show({ dataNodes: [node('block:x', 'Mystery', 'Data')] });
    expect(screen.queryByRole('button', { name: 'Mystery' })).not.toBeInTheDocument();
    expect(screen.queryByRole('heading', { name: 'Data' })).not.toBeInTheDocument();
  });
});
