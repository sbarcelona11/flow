import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { Node } from '@/types/generated';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock } from 'test/factories/moduleBlock';
import { buildNode } from 'test/factories/node';
import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { type LibraryEntry, libraryEntries } from './nodeLibrary';
import { readPicks, recordPick, toggleFavourite } from './nodePicks';
import { NodeSearch } from './NodeSearch';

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

function Host({
  entries,
  contractFailed = false,
  onPick,
}: {
  entries: LibraryEntry[];
  contractFailed?: boolean;
  onPick: (entry: LibraryEntry) => void;
}) {
  const [opened, setOpened] = useState(false);
  return (
    <>
      <button type="button" onClick={() => setOpened(true)}>
        Add node
      </button>
      <NodeSearch
        opened={opened}
        anchor={null}
        entries={entries}
        contractFailed={contractFailed}
        userId={1}
        projectId={2}
        onPick={onPick}
        onClose={() => setOpened(false)}
      />
    </>
  );
}

async function open({ entries = build(), contractFailed = false, onPick = vi.fn() } = {}) {
  const user = userEvent.setup();
  renderPage(<Host entries={entries} contractFailed={contractFailed} onPick={onPick} />);
  await user.click(screen.getByRole('button', { name: 'Add node' }));
  return { user, onPick, input: screen.getByRole('combobox', { name: 'Search nodes' }) };
}

const optionNames = () => screen.getAllByRole('option').map((option) => option.textContent);
const activeOption = (input: HTMLElement) =>
  screen.getAllByRole('option').find((option) => option.id === input.getAttribute('aria-activedescendant'));

beforeEach(() => localStorage.clear());

describe('NodeSearch', () => {
  it('filters as you type and announces the count', async () => {
    const { user, input } = await open();

    expect(input).toHaveFocus();
    expect(screen.getByRole('status')).toHaveTextContent('9 nodes');

    await user.type(input, 'TRANS');
    expect(screen.getAllByRole('option')).toHaveLength(1);
    expect(screen.getByRole('option', { name: 'Transform data' })).toBeInTheDocument();
    expect(screen.getByRole('status')).toHaveTextContent(/^1 node$/);

    await user.type(input, 'x');
    expect(screen.queryByRole('option')).not.toBeInTheDocument();
    expect(screen.getByRole('status')).toHaveTextContent('0 nodes');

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

  it('toggles a favourite from the star', async () => {
    const entries = build();
    const { user } = await open({ entries });

    const star = screen.getByRole('button', { name: 'Favourite Approval' });
    expect(star).toHaveAttribute('aria-pressed', 'false');
    await user.click(star);

    expect(readPicks(1, 2, known(entries)).favourites).toEqual(['step:approval']);
    expect(within(screen.getByRole('group', { name: 'Favourites' })).getByRole('option')).toHaveAccessibleName(
      'Approval',
    );
    expect(screen.getAllByRole('button', { name: 'Favourite Approval' })[0]).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('combobox', { name: 'Search nodes' })).toBeInTheDocument();

    await user.click(screen.getAllByRole('button', { name: 'Favourite Approval' })[0]);
    expect(readPicks(1, 2, known(entries)).favourites).toEqual([]);
    expect(screen.queryByRole('group', { name: 'Favourites' })).not.toBeInTheDocument();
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
    expect(optionNames()).toEqual(
      ['Agent step', 'Action', 'Approval', 'Wait'].map((name) => expect.stringContaining(name)),
    );
  });

  it('says nothing about loading when the contract came back', async () => {
    await open();

    expect(screen.queryByText('Some nodes could not be loaded.')).not.toBeInTheDocument();
  });
});
