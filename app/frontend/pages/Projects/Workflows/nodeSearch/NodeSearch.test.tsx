import '@testing-library/jest-dom/vitest';
import { type ComponentProps, useState } from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import type { Node } from '@/types/generated';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock } from 'test/factories/moduleBlock';
import { buildNode } from 'test/factories/node';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { type LibraryEntry, libraryEntries } from './nodeLibrary';
import { readPicks, recordPick, toggleFavourite } from './nodePicks';
import { NodeSearch } from './NodeSearch';
import type { TypedOffer } from './typedSearch';

const contract: { nodes: Node[] } = {
  nodes: [
    buildNode({ id: 'step:agent', name: 'Agent step', category: 'AI', outPorts: { output: 'aixle/file@1' } }),
    buildNode({ id: 'step:approval', name: 'Approval', category: 'Review' }),
    buildNode({ id: 'step:wait', name: 'Wait', category: 'Review' }),
    buildNode({ id: 'step:action', name: 'Action', category: 'Apps' }),
    buildNode({
      id: 'action:transform',
      name: 'Transform data',
      category: 'Data',
      effect: 'read',
      inPorts: { rows: 'list<aixle/record@1>' },
      outPorts: { result: 'aixle/record@1' },
      settings: { type: 'object', properties: { expression: {}, cache: {} } },
    }),
    buildNode({ id: 'block:acme/lookup@1', name: 'Lookup', category: 'Apps', origin: 'project', effect: 'read' }),
    buildNode({ id: 'block:aixle/summarize-text@1', name: 'Summarize text', category: 'AI', origin: 'builtin' }),
  ],
};

const notify = buildCompanyBlock({ key: 'acme/notify@1', label: 'Notify', effect: 'send' });
const slack = buildCompanyBlock({
  key: 'acme/post@1',
  label: 'Post to Slack',
  effect: 'send',
  available: false,
  unavailableReason: 'Needs a Slack connector.',
});

const build = (nodes: Node[] = contract.nodes, company = [notify, slack]) =>
  libraryEntries({
    nodes,
    blocks: [buildBlock({ key: 'acme/lookup@1' })],
    company,
    actionsEnabled: true,
    logicEnabled: true,
    canInsertComposites: true,
  });

const notifyId = 'company:acme/crm@1#acme/notify@1';

const entryNamed = (entries: LibraryEntry[], name: string) => entries.find((entry) => entry.name === name)!;
const known = (entries: LibraryEntry[]) => new Set(entries.map((entry) => entry.id));

interface HostProps {
  entries: LibraryEntry[];
  contractFailed: boolean;
  onPick: (entry: LibraryEntry) => void;
  userId: number | null;
  restoreFocus?: boolean;
  /** False: the opener leaves the page when the search closes. */
  openerStays: boolean;
  /** Passes the "Port menu" button as where focus goes back to. */
  withReturnTarget?: boolean;
}

function Host({ entries, contractFailed, onPick, userId, restoreFocus, openerStays, withReturnTarget }: HostProps) {
  const [opened, setOpened] = useState(false);
  const [openedOnce, setOpenedOnce] = useState(false);
  const [returnTarget, setReturnTarget] = useState<HTMLButtonElement | null>(null);
  return (
    <>
      <button type="button" ref={setReturnTarget}>
        Port menu
      </button>
      {(openerStays || !openedOnce || opened) && (
        <button
          type="button"
          onClick={() => {
            setOpened(true);
            setOpenedOnce(true);
          }}
        >
          Add node
        </button>
      )}
      <NodeSearch
        opened={opened}
        anchor={null}
        entries={entries}
        contractFailed={contractFailed}
        userId={userId}
        projectId={2}
        restoreFocus={restoreFocus}
        returnFocusTo={withReturnTarget ? returnTarget : null}
        onPick={onPick}
        onClose={() => setOpened(false)}
      />
    </>
  );
}

async function open({
  entries = build(),
  contractFailed = false,
  onPick = vi.fn(),
  userId = 1 as number | null,
  restoreFocus = undefined as boolean | undefined,
  openerStays = true,
  withReturnTarget = false,
} = {}) {
  const user = userEvent.setup();
  renderPage(
    <Host
      entries={entries}
      contractFailed={contractFailed}
      onPick={onPick}
      userId={userId}
      restoreFocus={restoreFocus}
      openerStays={openerStays}
      withReturnTarget={withReturnTarget}
    />,
  );
  await user.click(screen.getByRole('button', { name: 'Add node' }));
  return { user, onPick, input: screen.getByRole('combobox', { name: 'Search nodes' }) };
}

const optionNames = () => screen.getAllByRole('option').map((option) => option.textContent);
const activeOption = (input: HTMLElement) =>
  screen.getAllByRole('option').find((option) => option.id === input.getAttribute('aria-activedescendant'));

beforeEach(() => localStorage.clear());
afterEach(() => vi.restoreAllMocks());

describe('NodeSearch', () => {
  it('filters as you type and announces the count', async () => {
    const { user, input, onPick } = await open();

    expect(input).toHaveFocus();
    expect(screen.getByRole('status')).toHaveTextContent('9 nodes');

    await user.type(input, 'TRANS');
    expect(screen.getAllByRole('option')).toHaveLength(1);
    expect(screen.getByRole('option', { name: 'Transform data' })).toBeInTheDocument();
    expect(screen.getByRole('status')).toHaveTextContent(/^1 node$/);
    expect(screen.queryByText('No nodes match.')).not.toBeInTheDocument();

    await user.type(input, 'x');
    expect(screen.queryByRole('option')).not.toBeInTheDocument();
    expect(screen.getByRole('status')).toHaveTextContent('0 nodes');
    expect(screen.queryByRole('listbox')).not.toBeInTheDocument();
    expect(input).toHaveAttribute('aria-expanded', 'false');
    expect(input).not.toHaveAttribute('aria-controls');
    expect(screen.getByText('No nodes match.')).toBeInTheDocument();
    await user.keyboard('{ArrowDown}{ArrowUp}{End}{Home}{Enter}');
    expect(onPick).not.toHaveBeenCalled();

    const announced = screen.getByRole('status').textContent;
    await user.type(input, 'y');
    expect(screen.getByRole('status')).toHaveTextContent('0 nodes');
    expect(screen.getByRole('status').textContent).not.toBe(announced);
  });

  it('lists favourites and recents above the categories, and categories only for a query', async () => {
    const entries = build();
    recordPick(1, 2, 'step:wait');
    toggleFavourite(1, 2, 'block:acme/lookup@1');
    const { user, input } = await open({ entries });

    const groups = screen.getAllByRole('group');
    expect(groups.map((group) => within(group).getAllByRole('option').length)).toEqual([1, 1, 2, 2, 1, 2, 2]);
    ['Favourites', 'Recent', 'AI', 'Apps', 'Data', 'Review', 'Delivery'].forEach((name, index) =>
      expect(groups[index]).toHaveAccessibleName(name),
    );
    expect(within(groups[0]).getByRole('option', { name: 'Lookup' })).toBeInTheDocument();
    expect(within(groups[1]).getByRole('option', { name: 'Wait' })).toBeInTheDocument();
    const ids = screen.getAllByRole('option').map((option) => option.id);
    expect(new Set(ids).size).toBe(ids.length);
    expect(screen.getByRole('status')).toHaveTextContent('9 nodes');

    await user.type(input, 'a');
    expect(screen.queryByRole('group', { name: 'Favourites' })).not.toBeInTheDocument();
    expect(screen.queryByRole('group', { name: 'Recent' })).not.toBeInTheDocument();
  });

  it('narrows to company blocks with the Company filter', async () => {
    const { user } = await open();

    expect(screen.getAllByRole('radio').map((radio) => radio.getAttribute('value'))).toEqual([
      'all',
      'project',
      'company',
      'aixle',
    ]);
    await user.click(screen.getByRole('radio', { name: 'Company' }));

    expect(optionNames()).toEqual([expect.stringContaining('Notify'), expect.stringContaining('Post to Slack')]);
    expect(screen.getByRole('status')).toHaveTextContent('2 nodes');
  });

  it('offers only the origins some node has', async () => {
    await open({ entries: build(contract.nodes, []).filter((entry) => entry.origin !== 'project') });

    expect(screen.getAllByRole('radio').map((radio) => radio.getAttribute('value'))).toEqual(['all', 'aixle']);
    expect(screen.getByRole('radio', { name: 'All' })).toBeChecked();
    expect(screen.getByRole('radio', { name: 'Aixle' })).toBeInTheDocument();
  });

  it('moves the active option with the arrow keys, Home and End', async () => {
    const { user, input } = await open();
    const options = screen.getAllByRole('option');

    expect(input).toHaveAttribute('aria-expanded', 'true');
    expect(input).toHaveAttribute('aria-controls', screen.getByRole('listbox').id);
    expect(activeOption(input)).toBe(options[0]);
    expect(options[0]).toHaveAttribute('aria-selected', 'true');

    await user.keyboard('{ArrowDown}{ArrowDown}');
    expect(activeOption(input)).toBe(options[2]);
    expect(screen.getByRole('region', { name: 'Action' })).toBeInTheDocument();
    expect(options[2]).toHaveAttribute('aria-selected', 'true');
    expect(options[0]).toHaveAttribute('aria-selected', 'false');

    await user.keyboard('{ArrowUp}');
    expect(activeOption(input)).toBe(options[1]);

    await user.keyboard('{End}');
    expect(activeOption(input)).toBe(options[options.length - 1]);
    await user.keyboard('{ArrowDown}');
    expect(activeOption(input)).toBe(options[options.length - 1]);

    await user.keyboard('{Home}');
    expect(activeOption(input)).toBe(options[0]);
    await user.keyboard('{ArrowUp}');
    expect(activeOption(input)).toBe(options[0]);
  });

  it('picks the active option with Enter and records it as recent', async () => {
    const entries = build();
    let recentsAtPick: string[] = [];
    const onPick = vi.fn(() => {
      recentsAtPick = readPicks(1, 2, known(entries)).recents;
    });
    const { user, input } = await open({ entries, onPick });

    await user.type(input, 'data');
    await user.keyboard('{Enter}');

    expect(onPick).toHaveBeenCalledExactlyOnceWith(entryNamed(entries, 'Transform data'));
    expect(recentsAtPick).toEqual(['action:transform']);
    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Add node' })).toHaveFocus();
  });

  it('leaves focus to the host after a pick when asked, and still returns it on Escape', async () => {
    const { user, onPick } = await open({ restoreFocus: false });

    await user.keyboard('{Enter}');
    expect(onPick).toHaveBeenCalledOnce();
    expect(screen.getByRole('button', { name: 'Add node' })).not.toHaveFocus();
    expect(document.body).toHaveFocus();

    await user.click(screen.getByRole('button', { name: 'Add node' }));
    await user.keyboard('{Escape}');
    expect(screen.getByRole('button', { name: 'Add node' })).toHaveFocus();
  });

  it('closes quietly when the opener has left the page', async () => {
    const { user } = await open({ openerStays: false });

    await user.keyboard('{Escape}');

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Add node' })).not.toBeInTheDocument();
    expect(document.body).toHaveFocus();
  });

  it('returns focus to the element it was given when the opener has left the page', async () => {
    const { user } = await open({ openerStays: false, withReturnTarget: true });

    await user.keyboard('{Escape}');

    expect(screen.getByRole('button', { name: 'Port menu' })).toHaveFocus();
  });

  it('scrolls only when the active option changes', async () => {
    const scroll = vi.spyOn(HTMLElement.prototype, 'scrollIntoView');
    toggleFavourite(1, 2, 'step:wait');
    const { user } = await open();
    const options = screen.getAllByRole('option');
    scroll.mockClear();

    await user.keyboard('{ArrowDown}');
    expect(scroll).toHaveBeenCalledOnce();
    expect(scroll.mock.contexts[0]).toBe(options[1]);

    await user.keyboard('{ArrowUp}');
    scroll.mockClear();
    await user.click(within(screen.getByRole('group', { name: 'Review' })).getByLabelText('Favourite Approval'));
    expect(screen.getAllByRole('option')[1]).toHaveAccessibleName('Approval');
    expect(scroll).not.toHaveBeenCalled();
  });

  it('picks an option on click', async () => {
    const entries = build();
    const { user, onPick } = await open({ entries });

    await user.click(screen.getByRole('option', { name: 'Notify' }));

    expect(onPick).toHaveBeenCalledExactlyOnceWith(entryNamed(entries, 'Notify'));
    expect(readPicks(1, 2, known(entries)).recents).toEqual([notifyId]);
    expect(screen.queryByRole('listbox')).not.toBeInTheDocument();
  });

  it('closes on Escape and returns focus', async () => {
    const { user, onPick } = await open();

    await user.keyboard('{Escape}');

    expect(screen.queryByRole('combobox', { name: 'Search nodes' })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Add node' })).toHaveFocus();
    expect(onPick).not.toHaveBeenCalled();
  });

  it('shows the node card for the active option', async () => {
    const { user, input } = await open();

    await user.type(input, 'transform');
    const card = screen.getByRole('region', { name: 'Transform data' });

    expect(within(card).getByText('Data')).toBeInTheDocument();
    expect(within(card).getByText('Aixle')).toBeInTheDocument();
    expect(within(card).getByText('Read')).toBeInTheDocument();
    expect(within(card).getByText('rows: list of record')).toBeInTheDocument();
    expect(within(card).getByText('result: record')).toBeInTheDocument();
    expect(within(card).getByText('cache, expression')).toBeInTheDocument();

    await user.clear(input);
    await user.type(input, 'notify');
    const company = screen.getByRole('region', { name: 'Notify' });
    expect(within(company).getByText('Company')).toBeInTheDocument();
    expect(within(company).getByText('Send')).toBeInTheDocument();
    expect(within(company).getByText('items: text')).toBeInTheDocument();

    await user.clear(input);
    await user.type(input, 'summar');
    expect(within(screen.getByRole('region', { name: 'Summarize text' })).getByText('Aixle')).toBeInTheDocument();
  });

  it('shows name, category, effect and ports on a row', async () => {
    const { user, input } = await open();

    await user.type(input, 'transform');

    expect(screen.getByRole('option', { name: 'Transform data' })).toHaveAccessibleDescription(
      'Data Read in: list of record → out: record',
    );
  });

  it('toggles the active node as a favourite from the node card', async () => {
    const entries = build();
    const { user, input } = await open({ entries });
    const review = () => screen.getByRole('group', { name: 'Review' });

    await user.keyboard('{ArrowDown>5/}');
    expect(activeOption(input)).toBe(within(review()).getByRole('option', { name: 'Approval' }));
    expect(screen.getAllByRole('button', { name: 'Favourite Approval' })).toHaveLength(1);
    expect(within(screen.getByRole('listbox')).queryAllByRole('button')).toEqual([]);

    await user.tab();
    const star = within(screen.getByRole('region', { name: 'Approval' })).getByRole('button', {
      name: 'Favourite Approval',
    });
    expect(star).toHaveFocus();
    expect(star).toHaveAttribute('aria-pressed', 'false');

    await user.keyboard('{Enter}');
    expect(readPicks(1, 2, known(entries)).favourites).toEqual(['step:approval']);
    expect(within(screen.getByRole('group', { name: 'Favourites' })).getByRole('option')).toHaveAccessibleName(
      'Approval',
    );
    expect(star).toHaveAttribute('aria-pressed', 'true');
    expect(activeOption(input)).toBe(within(review()).getByRole('option', { name: 'Approval' }));

    await user.keyboard('{Enter}');
    expect(readPicks(1, 2, known(entries)).favourites).toEqual([]);
    expect(screen.queryByRole('group', { name: 'Favourites' })).not.toBeInTheDocument();
    expect(activeOption(input)).toBe(within(review()).getByRole('option', { name: 'Approval' }));

    await user.keyboard('{Enter}');
    await user.click(input);
    await user.keyboard('{Home}');
    expect(activeOption(input)).toBe(
      within(screen.getByRole('group', { name: 'Favourites' })).getByRole('option', { name: 'Approval' }),
    );
    await user.tab();
    await user.keyboard('{Enter}');
    expect(activeOption(input)).toBe(within(review()).getByRole('option', { name: 'Approval' }));
  });

  it('toggles a favourite from a row star with the mouse and keeps the active option', async () => {
    const entries = build();
    const { user, input } = await open({ entries });
    const rowStar = within(screen.getByRole('group', { name: 'Review' })).getByLabelText('Favourite Wait');
    expect(rowStar).toHaveAttribute('tabindex', '-1');

    await user.click(rowStar);

    expect(readPicks(1, 2, known(entries)).favourites).toEqual(['step:wait']);
    expect(within(screen.getByRole('group', { name: 'Favourites' })).getByLabelText('Favourite Wait')).toHaveAttribute(
      'aria-pressed',
      'true',
    );
    expect(input).toHaveFocus();
    expect(activeOption(input)).toBe(
      within(screen.getByRole('group', { name: 'AI' })).getByRole('option', { name: 'Agent step' }),
    );
  });

  it('offers no favourites without a user', async () => {
    await open({ userId: null });

    expect(screen.queryAllByLabelText(/^Favourite/)).toEqual([]);
    expect(screen.getAllByRole('option').length).toBeGreaterThan(0);
  });

  it('does not pick an unavailable company block', async () => {
    const { user, input, onPick } = await open();

    await user.type(input, 'slack');
    const option = screen.getByRole('option', { name: 'Post to Slack' });

    expect(option).toHaveAttribute('aria-disabled', 'true');
    expect(option).toHaveAccessibleDescription(/Needs a Slack connector\./);
    expect(activeOption(input)).toBe(option);
    await user.keyboard('{Enter}');
    await user.click(option);

    expect(onPick).not.toHaveBeenCalled();
    expect(input).toBeInTheDocument();
  });

  it('says some nodes could not be loaded', async () => {
    await open({ entries: build([], []), contractFailed: true });

    expect(screen.getByText('Some nodes could not be loaded.')).toBeInTheDocument();
    expect(screen.getByRole('combobox', { name: 'Search nodes' })).toHaveAccessibleDescription(
      'Some nodes could not be loaded.',
    );
    expect(optionNames()).toEqual(
      ['Agent step', 'Action', 'Approval', 'Wait'].map((name) => expect.stringContaining(name)),
    );
  });

  it('says nothing about loading when the contract came back', async () => {
    await open();

    expect(screen.queryByText('Some nodes could not be loaded.')).not.toBeInTheDocument();
    expect(screen.getByRole('combobox', { name: 'Search nodes' })).toHaveAccessibleDescription('');
  });

  describe('typed mode', () => {
    const merge = buildNode({
      id: 'block:aixle/merge-text@1',
      name: 'Merge text',
      category: 'AI',
      origin: 'builtin',
      inPorts: { left: 'aixle/string@1', right: 'aixle/string@1' },
    });
    const entries = build([...contract.nodes, merge]);
    const offer = (name: string, port: string, extra: Partial<TypedOffer> = {}): TypedOffer => ({
      entry: entryNamed(entries, name),
      port,
      type: 'aixle/string@1',
      note: null,
      checked: true,
      ...extra,
    });
    const TITLE = 'Connect from Brief: topic (text)';

    function TypedHost({ typed, onPick }: { typed: Typed; onPick: (entry: LibraryEntry, port?: string) => void }) {
      const [all, setAll] = useState(false);
      return (
        <NodeSearch
          opened
          anchor={{ x: 10, y: 10 }}
          entries={entries}
          contractFailed={false}
          userId={1}
          projectId={2}
          typed={all ? null : { ...typed, onShowAll: () => setAll(true) }}
          onPick={onPick}
          onClose={vi.fn()}
        />
      );
    }
    type Typed = Omit<NonNullable<ComponentProps<typeof NodeSearch>['typed']>, 'onShowAll'>;

    const openTyped = (typed: Typed) => {
      const onPick = vi.fn();
      const view = renderPage(<TypedHost typed={typed} onPick={onPick} />);
      return { onPick, view, user: userEvent.setup(), input: screen.getByRole('combobox', { name: 'Search nodes' }) };
    };

    it('lists only the offers in typed mode, with the server note', async () => {
      const { user, onPick } = openTyped({
        title: TITLE,
        status: 'ready',
        offers: [offer('Transform data', 'rows', { note: 'Each line becomes one record.' }), offer('Notify', 'items')],
      });

      expect(screen.getByText(TITLE)).toBeInTheDocument();
      expect(screen.getAllByRole('option')).toHaveLength(2);
      expect(screen.getByRole('option', { name: 'Transform data' })).toHaveAccessibleDescription(
        /Each line becomes one record\./,
      );
      expect(screen.getByRole('option', { name: 'Notify' })).toBeInTheDocument();
      expect(screen.queryByRole('option', { name: 'Approval' })).not.toBeInTheDocument();
      expect(screen.queryByRole('group', { name: 'Recent' })).not.toBeInTheDocument();

      await user.keyboard('{Enter}');
      expect(onPick).toHaveBeenCalledExactlyOnceWith(entryNamed(entries, 'Transform data'), 'rows');
    });

    it('lists one option per fitting port when a node has several', async () => {
      const { user, onPick, input } = openTyped({
        title: TITLE,
        status: 'ready',
        offers: [offer('Merge text', 'left'), offer('Merge text', 'right'), offer('Notify', 'items')],
      });

      expect(screen.getAllByRole('option').map((option) => option.textContent)).toEqual([
        expect.stringContaining('Merge text → left'),
        expect.stringContaining('Merge text → right'),
        expect.stringContaining('Notify'),
      ]);
      expect(screen.getByRole('option', { name: 'Notify' })).toBeInTheDocument();

      await user.keyboard('{ArrowDown}');
      expect(activeOption(input)).toBe(screen.getByRole('option', { name: 'Merge text → right' }));
      await user.click(screen.getByRole('option', { name: 'Merge text → right' }));
      expect(onPick).toHaveBeenCalledExactlyOnceWith(entryNamed(entries, 'Merge text'), 'right');
    });

    it('counts a node with several fitting ports once', () => {
      openTyped({
        title: TITLE,
        status: 'ready',
        offers: [offer('Merge text', 'left'), offer('Merge text', 'right')],
      });

      expect(screen.getAllByRole('option')).toHaveLength(2);
      expect(screen.getByRole('status')).toHaveTextContent('1 node fits');
    });

    it('announces checking, the count, and a failed check', () => {
      const { view, onPick } = openTyped({ title: TITLE, status: 'checking', offers: [] });
      const rerender = (typed: Typed) => view.rerender(<TypedHost typed={typed} onPick={onPick} />);

      expect(screen.getByRole('status')).toHaveTextContent('Checking which nodes fit…');
      expect(screen.queryByRole('option')).not.toBeInTheDocument();

      rerender({ title: TITLE, status: 'ready', offers: [offer('Notify', 'items'), offer('Merge text', 'left')] });
      expect(screen.getByRole('status')).toHaveTextContent('2 nodes fit');
      expect(screen.getByRole('option', { name: 'Notify' })).not.toHaveAccessibleDescription(/not checked/);

      rerender({ title: TITLE, status: 'failed', offers: [offer('Notify', 'items', { checked: false })] });
      expect(screen.getByRole('status')).toHaveTextContent(
        'The type check could not be reached. Every node with a port is shown.',
      );
      expect(screen.getByRole('option', { name: 'Notify' })).toHaveAccessibleDescription(/not checked/);
    });

    it('shows every node again from Show all nodes', async () => {
      const { user, onPick, input } = openTyped({ title: TITLE, status: 'ready', offers: [offer('Notify', 'items')] });
      expect(screen.getAllByRole('option')).toHaveLength(1);

      await user.click(screen.getByRole('button', { name: 'Show all nodes' }));

      expect(screen.queryByText(TITLE)).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Show all nodes' })).not.toBeInTheDocument();
      expect(screen.getAllByRole('option').length).toBeGreaterThan(1);
      expect(screen.getByRole('status')).toHaveTextContent('10 nodes');
      expect(input).toHaveFocus();
      await user.click(screen.getByRole('option', { name: 'Approval' }));
      expect(onPick).toHaveBeenCalledExactlyOnceWith(entryNamed(entries, 'Approval'));
    });
  });
});
