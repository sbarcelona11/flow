import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { buildAixleBlock } from 'test/factories/aixleBlock';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { fireEvent, renderPage, screen, userEvent, within } from 'test/renderPage';

import { BLOCK_DRAG_TYPE, BlockLibrary } from './BlockLibrary';
import type { Blocks } from './useBlocks';

const loaded = (overrides: Partial<Blocks> = {}): Blocks => ({
  status: 'ready',
  blocks: [],
  aixleStatus: 'ready',
  aixle: [],
  companyStatus: 'ready',
  company: [],
  companyTruncated: false,
  wantSource: vi.fn(),
  retry: vi.fn(),
  ...overrides,
});

function show(blocks: Blocks, overrides: Partial<Parameters<typeof BlockLibrary>[0]> = {}) {
  const props = { onPick: vi.fn(), onInstall: vi.fn(), canInsertComposites: true, projectId: 7, ...overrides };
  renderPage(<BlockLibrary blocks={blocks} {...props} />);
  return props;
}

const openTab = (name: string) => userEvent.click(screen.getByRole('tab', { name }));

describe('Projects/Workflows/BlockLibrary', () => {
  it('shows This project, Your company and Aixle tabs with the empty text of each', async () => {
    const blocks = loaded();
    show(blocks);

    expect(screen.getAllByRole('tab').map((tab) => tab.textContent)).toEqual(['This project', 'Your company', 'Aixle']);
    expect(screen.getByText('No blocks in this project yet.')).toBeInTheDocument();
    await openTab('Your company');
    expect(screen.getByText('Your company has not shared any blocks yet.')).toBeInTheDocument();
    expect(blocks.wantSource).toHaveBeenCalledWith('company');
    await openTab('Aixle');
    expect(screen.getByText('No Aixle blocks match.')).toBeInTheDocument();
    expect(blocks.wantSource).toHaveBeenCalledWith('aixle');
  });

  it('inserts a project block when it is picked', async () => {
    const block = buildBlock({ label: 'Fetch' });
    const props = show(loaded({ blocks: [block] }));

    await userEvent.click(screen.getByRole('button', { name: /Fetch/ }));

    expect(props.onPick).toHaveBeenCalledWith(block);
  });

  it('inserts an Aixle block as a composite that can be expanded', async () => {
    const props = show(loaded({ aixle: [buildAixleBlock({ label: 'Draft with an agent' })] }));

    await openTab('Aixle');
    await userEvent.click(screen.getByRole('button', { name: /Draft with an agent/ }));

    expect(props.onPick).toHaveBeenCalledWith(
      expect.objectContaining({ key: 'aixle/draft-with-agent@1', executor: 'composite' }),
    );
  });

  it('shows each entry with its description, ports, effect and version', () => {
    show(
      loaded({
        blocks: [buildBlock({ description: 'Gets the item', ports: { in: { id: 'x' }, out: { item: 'y' } } })],
      }),
    );

    const entry = screen.getByRole('listitem');
    expect(entry).toHaveTextContent('Gets the item');
    expect(entry).toHaveTextContent('id → item');
    expect(entry).toHaveTextContent('Read');
    expect(entry).toHaveTextContent('v1');
  });

  it('hides composites where they cannot be inserted', () => {
    show(loaded({ blocks: [buildCompositeBlock(), buildBlock({ label: 'Fetch' })] }), { canInsertComposites: false });

    expect(screen.queryByRole('button', { name: /Invoice flow/ })).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: /Fetch/ })).toBeInTheDocument();
  });

  it('offers Install and add for an available company block and only reports it', async () => {
    const entry = buildCompanyBlock({ label: 'Lookup' });
    const props = show(loaded({ company: [entry] }));

    await openTab('Your company');
    await userEvent.click(screen.getByRole('button', { name: 'Install and add Lookup' }));

    expect(props.onInstall).toHaveBeenCalledWith(entry);
    expect(props.onPick).not.toHaveBeenCalled();
  });

  it('shows Installed and Update available instead of Install and add', async () => {
    show(
      loaded({
        company: [
          buildCompanyBlock({ key: 'acme/a@1', label: 'Same', state: 'installed', installId: 4, installedVersion: 1 }),
          buildCompanyBlock({
            key: 'acme/b@1',
            label: 'Newer',
            state: 'update_available',
            installId: 5,
            installedVersion: 1,
            package: { ref: 'acme/crm@3', namespace: 'acme', slug: 'crm', version: 3, name: 'Crm' },
          }),
        ],
      }),
    );

    await openTab('Your company');

    expect(screen.queryByRole('button', { name: 'Install and add' })).not.toBeInTheDocument();
    expect(screen.getAllByText('Installed')).toHaveLength(2);
    const link = screen.getByRole('link', { name: 'Update available for Newer' });
    expect(link.getAttribute('href')).toMatch(/\/template_installs\/5\/upgrade\/new\?version=3$/);
    expect(link).toHaveAttribute('target', '_blank');
    expect(link).toHaveAttribute('rel', expect.stringContaining('noopener'));
  });

  it('shows a revoked install as revoked, with nothing to install', async () => {
    show(
      loaded({
        company: [
          buildCompanyBlock({
            state: 'revoked',
            installId: 4,
            installedVersion: 1,
            available: false,
            unavailableReason: 'The installed version was revoked.',
          }),
        ],
      }),
    );

    await openTab('Your company');

    expect(screen.getByText('Revoked')).toBeInTheDocument();
    expect(screen.getByText('The installed version was revoked.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install and add' })).not.toBeInTheDocument();
  });

  it('keeps two packages that ship the same block key apart', async () => {
    show(
      loaded({
        company: [
          buildCompanyBlock({ label: 'Lookup A' }),
          buildCompanyBlock({
            label: 'Lookup B',
            package: { ref: 'acme/other@1', namespace: 'acme', slug: 'other', version: 1, name: 'Other' },
          }),
        ],
      }),
    );

    await openTab('Your company');

    expect(screen.getByRole('button', { name: 'Install and add Lookup A' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Install and add Lookup B' })).toBeInTheDocument();
    expect(screen.getAllByRole('listitem').map((row) => row.textContent)).toEqual([
      expect.stringContaining('from acme/crm@1'),
      expect.stringContaining('from acme/other@1'),
    ]);
  });

  it("shows a block that can't be added as disabled with its reason", async () => {
    show(
      loaded({
        company: [
          buildCompanyBlock({ available: false, unavailableReason: 'This block was published from this project.' }),
        ],
      }),
    );

    await openTab('Your company');

    expect(screen.getByRole('button', { name: 'Install and add Lookup' })).toHaveAccessibleDescription(
      'This block was published from this project.',
    );
    expect(screen.getByRole('button', { name: 'Install and add Lookup' })).toBeDisabled();
  });

  it('shows a project block that cannot be used as disabled with its reason', () => {
    const props = show(
      loaded({ blocks: [buildBlock({ status: 'invalid', available: false, unavailableReason: 'It is broken.' })] }),
    );

    expect(screen.getByRole('button', { name: /Fetch/ })).toHaveAccessibleDescription('It is broken.');
    expect(screen.getByRole('button', { name: /Fetch/ })).toBeDisabled();
    expect(props.onPick).not.toHaveBeenCalled();
  });

  it('shows where an installed block came from', () => {
    show(loaded({ blocks: [buildBlock({ fromPackage: { ref: 'acme/crm@2', trust: 'company' } })] }));

    expect(screen.getByText('from acme/crm@2')).toBeInTheDocument();
  });

  it('says when the company list was cut', async () => {
    show(loaded({ company: [buildCompanyBlock()], companyTruncated: true }));

    await openTab('Your company');

    expect(screen.getByText('Only the first 200 company blocks are listed.')).toBeInTheDocument();
  });

  it('narrows every tab with the search', async () => {
    show(
      loaded({
        blocks: [buildBlock({ label: 'Invoice lookup' }), buildBlock({ key: 'local/o@1', label: 'Other' })],
        company: [buildCompanyBlock({ label: 'Invoice sync' }), buildCompanyBlock({ label: 'Unrelated' })],
        aixle: [buildAixleBlock({ label: 'Invoice draft' }), buildAixleBlock({ key: 'aixle/z@1', label: 'Zed' })],
      }),
    );

    await userEvent.type(screen.getByRole('textbox', { name: 'Search blocks' }), 'invoice');

    expect(screen.getAllByRole('listitem')).toHaveLength(1);
    await openTab('Your company');
    expect(within(screen.getByRole('tabpanel')).getAllByRole('listitem')).toHaveLength(1);
    await openTab('Aixle');
    expect(within(screen.getByRole('tabpanel')).getAllByRole('listitem')).toHaveLength(1);
    await userEvent.clear(screen.getByRole('textbox', { name: 'Search blocks' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Search blocks' }), 'zzz');
    expect(screen.getByText('No block matches.')).toBeInTheDocument();
  });

  it('keeps the other tabs working when one source failed', async () => {
    show(loaded({ blocks: [buildBlock({ label: 'Fetch' })], companyStatus: 'error' }));

    await openTab('Your company');
    expect(screen.getByText('The blocks could not be loaded.')).toBeInTheDocument();
    await openTab('This project');
    expect(screen.getByRole('button', { name: /Fetch/ })).toBeInTheDocument();
  });

  it('says so while a source is loading', async () => {
    show(loaded({ aixleStatus: 'loading' }));

    await openTab('Aixle');

    expect(screen.getByText('Loading blocks…')).toBeInTheDocument();
  });

  it.each([
    ['project', 'This project', { status: 'error' }],
    ['company', 'Your company', { companyStatus: 'error' }],
    ['aixle', 'Aixle', { aixleStatus: 'error' }],
  ] as const)('offers Try again for a failed %s list, for that list only', async (source, tab, patch) => {
    const blocks = loaded(patch);
    show(blocks);

    await openTab(tab);
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));

    expect(blocks.retry).toHaveBeenCalledExactlyOnceWith(source);
  });

  it('offers no Try again while the lists are fine', () => {
    show(loaded());

    expect(screen.queryByRole('button', { name: 'Try again' })).not.toBeInTheDocument();
  });

  it('has no Aixle tab where a composite cannot be inserted', () => {
    show(loaded({ aixle: [buildAixleBlock()] }), { canInsertComposites: false });

    expect(screen.queryByRole('tab', { name: 'Aixle' })).not.toBeInTheDocument();
  });

  it('does not make the name of a company block look like a button', async () => {
    show(loaded({ company: [buildCompanyBlock({ label: 'Lookup' })] }));

    await openTab('Your company');

    expect(within(screen.getByRole('listitem')).getAllByRole('button')).toHaveLength(1);
  });
});

const dataTransfer = () => ({ setData: vi.fn(), effectAllowed: '' });
const entryOf = (name: RegExp) => screen.getByRole('button', { name }).closest('li')!;

describe('Projects/Workflows/BlockLibrary dragging', () => {
  it('a block entry can be dragged and carries its key', () => {
    show(loaded({ blocks: [buildBlock({ key: 'fetch@1', label: 'Fetch' })] }), { draggable: true });
    const transfer = dataTransfer();

    fireEvent.dragStart(entryOf(/Fetch/), { dataTransfer: transfer });

    expect(entryOf(/Fetch/)).toHaveAttribute('draggable', 'true');
    expect(transfer.setData).toHaveBeenCalledWith(BLOCK_DRAG_TYPE, 'fetch@1');
    expect(transfer.effectAllowed).toBe('copy');
  });

  it('describes the drag to assistive tech while Enter still adds the block', async () => {
    const props = show(loaded({ blocks: [buildBlock({ label: 'Fetch' })] }), { draggable: true });

    const button = screen.getByRole('button', { name: /Fetch/ });

    expect(button).toHaveAccessibleDescription('Drag onto the canvas to add it here, or press Enter to add it.');
    button.focus();
    await userEvent.keyboard('{Enter}');
    expect(props.onPick).toHaveBeenCalled();
  });

  it('does not make entries draggable unless asked', () => {
    show(loaded({ blocks: [buildBlock({ label: 'Fetch' })] }));

    expect(entryOf(/Fetch/)).not.toHaveAttribute('draggable');
  });

  it('does not make an unavailable block draggable', () => {
    show(
      loaded({ blocks: [buildBlock({ label: 'Fetch', available: false, unavailableReason: 'Needs a connection' })] }),
      {
        draggable: true,
      },
    );

    expect(entryOf(/Fetch/)).not.toHaveAttribute('draggable', 'true');
  });

  it('makes Aixle blocks draggable by their key', async () => {
    show(loaded({ aixle: [buildAixleBlock({ label: 'Draft with an agent' })] }), { draggable: true });
    await openTab('Aixle');
    const transfer = dataTransfer();

    fireEvent.dragStart(entryOf(/Draft with an agent/), { dataTransfer: transfer });

    expect(transfer.setData).toHaveBeenCalledWith(BLOCK_DRAG_TYPE, 'aixle/draft-with-agent@1');
  });

  it('keeps company blocks that are installed or not out of the drag', async () => {
    show(loaded({ company: [buildCompanyBlock({ label: 'Lookup', state: 'available' })] }), { draggable: true });
    await openTab('Your company');

    expect(screen.getByRole('listitem')).not.toHaveAttribute('draggable', 'true');
  });
});
