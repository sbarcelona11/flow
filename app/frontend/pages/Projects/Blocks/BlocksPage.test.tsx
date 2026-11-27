import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildModuleDefinition } from 'test/factories/apiConnector';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import BlocksPage from './BlocksPage';

const project = { id: 7, name: 'Polaris' };
const SHOW = 'GET /company/projects/7/module_definitions/31';
const APPROVE = 'POST /company/projects/7/module_definitions/31/approve';
const REJECT = 'POST /company/projects/7/module_definitions/31/reject';

const operation = {
  id: 11,
  name: 'create_invoice',
  summary: 'Create an invoice',
  effect: 'write' as const,
  httpMethod: 'POST',
  path: '/invoices',
  connectorName: 'billing',
  host: 'api.example.com',
  secretBindings: ['STRIPE_KEY → api.example.com'],
};

const manifest = {
  kind: 'block',
  slug: 'create-invoice',
  executor: 'action',
  config: { type: 'object', properties: { body: { type: 'object' } } },
  ports: { in: {}, out: { result: 'aixle/record@1' } },
};

const waiting = buildModuleDefinition({
  reviewState: 'waiting',
  enabled: false,
  origin: 'builder',
  originSessionId: 123,
  reviewedAt: null,
  createdBy: { id: 1, name: 'Ada' },
});

const shown = (overrides = {}) => ({
  ...waiting,
  manifest,
  calls: {
    resolved: true,
    connector: 'billing',
    operation: 'create_invoice',
    method: 'POST',
    path: '/invoices',
    host: 'api.example.com',
    effect: 'write',
    connectorState: 'reviewed',
    secretBindings: ['STRIPE_KEY → api.example.com'],
  },
  ...overrides,
});

const render = (props = {}, permissions: Record<string, boolean> = {}) =>
  renderAuthedPage(<BlocksPage />, {
    props: { project, definitions: [waiting], operations: [operation], truncated: false, ...props, ...permissions },
  });

describe('Projects/Blocks/BlocksPage', () => {
  beforeEach(() => {
    vi.mocked(router.reload).mockClear();
  });

  it('is the third tab next to MCP servers and REST APIs, and selects Blocks', () => {
    render({ definitions: [] });

    expect(screen.getByRole('tab', { name: 'Blocks' })).toHaveAttribute('aria-selected', 'true');
    expect(screen.getByRole('tab', { name: 'REST APIs' })).toHaveAttribute('aria-selected', 'false');
    expect(screen.getByText('No blocks yet')).toBeInTheDocument();
  });

  it('opens the publish dialog from the header when the server offers publishing, and hides it otherwise', async () => {
    answerFetch({
      'GET /company/projects/7/package_publications/new': {
        namespace: 'acme',
        connectors: [],
        blocks: [],
        workflows: [],
        published: [],
      },
    });
    const { unmount } = render({ definitions: [] }, { canPublish: true });

    await userEvent.click(screen.getByRole('button', { name: 'Publish to company catalog' }));
    expect(await screen.findByRole('dialog', { name: 'Publish to company catalog' })).toBeInTheDocument();
    unmount();

    render({ definitions: [] }, { canPublish: false });
    expect(screen.queryByRole('button', { name: 'Publish to company catalog' })).not.toBeInTheDocument();
  });

  it('groups blocks by status and says who proposed what', () => {
    render({
      definitions: [
        waiting,
        buildModuleDefinition({ id: 32, slug: 'live', key: 'local/live@1', label: 'Live one' }),
        buildModuleDefinition({ id: 33, label: 'Off one', enabled: false }),
        buildModuleDefinition({ id: 34, label: 'Broken one', status: 'invalid', reason: 'Connector gone' }),
        buildModuleDefinition({ id: 35, label: 'Old one', archivedAt: '2026-01-01T00:00:00Z' }),
      ],
    });

    for (const title of ['Waiting for review', 'Enabled', 'Disabled', 'Invalid', 'Archived']) {
      expect(screen.getByRole('region', { name: title })).toBeInTheDocument();
    }
    expect(screen.getByText('Proposed by Aixle Builder in session #123 (Ada)')).toBeInTheDocument();
    expect(screen.getByText('Connector gone')).toBeInTheDocument();
  });

  it('shows what a waiting block calls, which secret goes where and the effect, with the manifest shut', async () => {
    answerFetch({ [SHOW]: shown() });
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Review Create invoice' }));

    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
    expect(await within(drawer).findByText('/invoices on api.example.com')).toBeInTheDocument();
    expect(within(drawer).getByText('POST')).toBeInTheDocument();
    expect(within(drawer).getByText('STRIPE_KEY → api.example.com')).toBeInTheDocument();
    expect(within(drawer).getByText('Write')).toBeInTheDocument();
    expect(within(drawer).getByText('Settings: body')).toBeInTheDocument();
    expect(within(drawer).getByText('Gives: result: aixle/record@1')).toBeInTheDocument();
    expect(within(drawer).getByRole('button', { name: 'Advanced' })).toHaveAttribute('aria-expanded', 'false');
    expect(within(drawer).queryByText(/"executor"/)).not.toBeInTheDocument();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Advanced' }));
    expect(within(drawer).getByText(/"executor": "action"/)).toBeInTheDocument();
  });

  it('says when the connector a block was reviewed against has been replaced by another of the same name', async () => {
    answerFetch({
      [SHOW]: shown({
        reviewState: 'reviewed',
        status: 'invalid',
        reason: 'its connector was replaced; review the block again.',
        calls: { ...shown().calls, host: 'elsewhere.example.net', replaced: true },
      }),
    });
    render();

    await userEvent.click(screen.getByRole('button', { name: 'Review Create invoice' }));

    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
    expect(await within(drawer).findByText('/invoices on elsewhere.example.net')).toBeInTheDocument();
    expect(
      within(drawer).getByText(
        'This block was reviewed against another connector named billing, so it cannot be used. Save a new version to review it again.',
      ),
    ).toBeInTheDocument();
  });

  it('approves only on the click, sending the digest it displayed', async () => {
    const fetchSpy = answerFetch({ [SHOW]: shown(), [APPROVE]: { ...waiting, reviewState: 'reviewed' } });
    render();
    await userEvent.click(screen.getByRole('button', { name: 'Review Create invoice' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
    await within(drawer).findByText('/invoices on api.example.com');

    expect(fetchSpy.mock.calls.some(([url]) => String(url).endsWith('/approve'))).toBe(false);
    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve and enable' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalled());
    const call = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/approve'));
    expect(JSON.parse(String(call?.[1]?.body))).toEqual({ expectedDigest: 'digest-block-31' });
  });

  it('reloads the block and says it changed when the server answers 409', async () => {
    let loads = 0;
    answerFetch({
      [SHOW]: () => (++loads === 1 ? shown() : shown({ reviewDigest: 'digest-new', label: 'Create invoice' })),
      [APPROVE]: jsonResponse({ error: 'ModuleDefinition 31 changed after it was shown for review' }, 409),
    });
    render();
    await userEvent.click(screen.getByRole('button', { name: 'Review Create invoice' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
    await within(drawer).findByText('/invoices on api.example.com');

    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve and enable' }));

    expect(await within(drawer).findByText(/This changed while you were looking at it/)).toBeInTheDocument();
    expect(loads).toBe(2);
    expect(router.reload).not.toHaveBeenCalled();
  });

  it('rejects on its own click', async () => {
    const fetchSpy = answerFetch({ [SHOW]: shown(), [REJECT]: {} });
    render();
    await userEvent.click(screen.getByRole('button', { name: 'Review Create invoice' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
    await within(drawer).findByText('/invoices on api.example.com');

    await userEvent.click(within(drawer).getByRole('button', { name: 'Reject' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalled());
    expect(fetchSpy.mock.calls.some(([url]) => String(url).endsWith('/reject'))).toBe(true);
  });

  it('renders everything the manifest says as plain text', async () => {
    const hostile = '<img src=x onerror=alert(1)> **bold** [link](http://evil.example)';
    answerFetch({ [SHOW]: shown({ description: hostile, label: 'Create invoice' }) });
    render();
    await userEvent.click(screen.getByRole('button', { name: 'Review Create invoice' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });

    expect(await within(drawer).findByText(hostile)).toBeInTheDocument();
    expect(drawer.querySelector('img')).toBeNull();
    expect(drawer.querySelector('a')).toBeNull();
  });

  it('gives a viewer no action buttons, not even on a waiting block', async () => {
    answerFetch({ [SHOW]: shown() });
    renderAuthedPage(<BlocksPage />, {
      props: {
        project,
        definitions: [waiting, buildModuleDefinition({ id: 32, label: 'Live one' })],
        operations: [operation],
        truncated: false,
        projectPermissions: { canExecute: false, canManage: false, canManageCompany: false },
      },
    });

    expect(screen.queryByRole('button', { name: 'New block' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^(Disable|Enable|Archive|New version of)/ })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^Review / })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Details of Create invoice' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
    await within(drawer).findByText('/invoices on api.example.com');
    expect(within(drawer).queryByRole('button', { name: 'Approve and enable' })).not.toBeInTheDocument();
    expect(within(drawer).queryByRole('button', { name: 'Reject' })).not.toBeInTheDocument();
  });

  it('enables, disables and archives with their own clicks', async () => {
    const fetchSpy = answerFetch({
      'POST /company/projects/7/module_definitions/32/disable': {},
      'POST /company/projects/7/module_definitions/33/enable': {},
      'POST /company/projects/7/module_definitions/32/archive': {},
    });
    render({
      definitions: [
        buildModuleDefinition({ id: 32, label: 'Live one' }),
        buildModuleDefinition({ id: 33, label: 'Off one', enabled: false }),
      ],
    });

    await userEvent.click(screen.getByRole('button', { name: 'Disable Live one' }));
    await userEvent.click(screen.getByRole('button', { name: 'Enable Off one' }));
    await userEvent.click(screen.getByRole('button', { name: 'Archive Live one' }));
    await userEvent.click(await screen.findByRole('button', { name: 'Archive' }));

    await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(3));
    expect(fetchSpy.mock.calls.map(([url]) => String(url))).toEqual([
      '/company/projects/7/module_definitions/32/disable',
      '/company/projects/7/module_definitions/33/enable',
      '/company/projects/7/module_definitions/32/archive',
    ]);
  });

  describe('New block dialog', () => {
    const CREATE = 'POST /company/projects/7/module_definitions';

    it('makes a block from an operation after a summary of what it calls', async () => {
      const fetchSpy = answerFetch({ [CREATE]: { ...waiting, warnings: [] } });
      render({ definitions: [] });
      await userEvent.click(screen.getByRole('button', { name: 'New block' }));
      const dialog = await screen.findByRole('dialog', { name: 'New block' });

      await userEvent.click(within(dialog).getByRole('combobox', { name: 'Operation' }));
      await userEvent.click(await screen.findByRole('option', { name: 'create_invoice' }));
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Label' }), 'Create invoice');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Review' }));

      expect(within(dialog).getByText('/invoices on api.example.com')).toBeInTheDocument();
      expect(within(dialog).getByText('STRIPE_KEY → api.example.com')).toBeInTheDocument();
      expect(fetchSpy).not.toHaveBeenCalled();

      await userEvent.click(within(dialog).getByRole('button', { name: 'Create block' }));

      await waitFor(() => expect(router.reload).toHaveBeenCalled());
      const call = fetchSpy.mock.calls[0];
      expect(JSON.parse(String(call[1]?.body))).toEqual({
        fromOperation: {
          apiOperationId: 11,
          label: 'Create invoice',
          description: '',
          effect: 'write',
          namespace: 'local',
        },
      });
    });

    it('explains an empty operation list and links to the connectors page', async () => {
      render({ definitions: [], operations: [] });
      await userEvent.click(screen.getByRole('button', { name: 'New block' }));
      const dialog = await screen.findByRole('dialog', { name: 'New block' });

      expect(within(dialog).getByText(/This project has no REST operations yet\./)).toBeInTheDocument();
      expect(within(dialog).getByText(/paste a manifest under Advanced options/)).toBeInTheDocument();
      expect(within(dialog).getByRole('link', { name: 'Create a REST service' })).toHaveAttribute(
        'href',
        '/company/projects/7/api_connectors',
      );
      expect(within(dialog).getByRole('combobox', { name: 'Operation' })).toBeDisabled();
    });

    it('does not show the empty-list message when there are operations', async () => {
      render({ definitions: [] });
      await userEvent.click(screen.getByRole('button', { name: 'New block' }));
      const dialog = await screen.findByRole('dialog', { name: 'New block' });

      expect(within(dialog).queryByText(/no REST operations yet/)).not.toBeInTheDocument();
    });

    it('pastes a manifest under Advanced, which replaces the choices', async () => {
      const fetchSpy = answerFetch({ [CREATE]: { ...waiting, warnings: ['One setting was left out.'] } });
      render({ definitions: [] });
      await userEvent.click(screen.getByRole('button', { name: 'New block' }));
      const dialog = await screen.findByRole('dialog', { name: 'New block' });

      expect(within(dialog).queryByRole('textbox', { name: 'Paste a manifest instead' })).not.toBeInTheDocument();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Advanced' }));
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Paste a manifest instead' }), 'kind: block');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Review' }));
      await userEvent.click(within(dialog).getByRole('button', { name: 'Create block' }));

      expect(await within(dialog).findByText('One setting was left out.')).toBeInTheDocument();
      expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body))).toEqual({ manifest: 'kind: block' });
    });

    it('keeps the dialog open with the server refusal', async () => {
      answerFetch({ [CREATE]: jsonResponse({ error: 'slug is not valid' }, 422) });
      render({ definitions: [] });
      await userEvent.click(screen.getByRole('button', { name: 'New block' }));
      const dialog = await screen.findByRole('dialog', { name: 'New block' });
      await userEvent.click(within(dialog).getByRole('button', { name: 'Advanced' }));
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Paste a manifest instead' }), 'x');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Review' }));
      await userEvent.click(within(dialog).getByRole('button', { name: 'Create block' }));

      expect(await within(dialog).findByText('slug is not valid')).toBeInTheDocument();
    });
  });

  describe('newer versions', () => {
    const at = (id: number, version: number, overrides = {}) =>
      buildModuleDefinition({ id, version, key: `local/create-invoice@${version}`, ...overrides });

    it('says which newer version of a block is available, from the newest usable one', () => {
      render({
        definitions: [
          at(1, 1),
          at(2, 2),
          at(3, 3),
          at(4, 4, { enabled: false }),
          at(5, 5, { status: 'invalid' }),
          at(6, 1, { slug: 'other', key: 'local/other@1' }),
        ],
      });

      expect(screen.getAllByText('v3 available')).toHaveLength(2);
      expect(screen.queryByText('v4 available')).not.toBeInTheDocument();
      expect(screen.queryByText('v5 available')).not.toBeInTheDocument();
    });
  });

  describe('sharing a block with the company', () => {
    const reviewed = buildModuleDefinition({ id: 31, label: 'Create invoice', reviewState: 'reviewed' });
    const sharing = (overrides = {}) => ({
      shareable: true,
      reason: null,
      package: null,
      sharedThisVersion: false,
      usedByCount: 0,
      usedBy: [],
      connectorIds: [9],
      ...overrides,
    });
    const open = async (
      shown_sharing: object,
      props = {},
      permissions: Record<string, boolean> = { canPublish: true },
    ) => {
      answerFetch({
        [SHOW]: shown({ ...reviewed, sharing: shown_sharing }),
        'GET /company/projects/7/package_publications/new': {
          namespace: 'acme',
          connectors: [{ id: 9, name: 'billing', host: 'api.example.com', operations: 1 }],
          blocks: [{ id: 31, label: 'Create invoice', ref: 'local/create-invoice@1' }],
          workflows: [],
          published: [{ slug: 'billing', latestVersion: 2 }],
        },
      });
      render({ definitions: [reviewed], ...props }, permissions);
      await userEvent.click(screen.getByRole('button', { name: 'Details of Create invoice' }));
      return screen.findByRole('dialog', { name: 'Review: Create invoice' });
    };

    it('Share with your company opens the publication with the block preselected', async () => {
      const fetchSpy = vi.spyOn(globalThis, 'fetch');
      const drawer = await open(sharing());
      await userEvent.click(await within(drawer).findByRole('button', { name: 'Share with your company' }));

      const dialog = await screen.findByRole('dialog', { name: 'Publish to company catalog' });
      expect(await within(dialog).findByRole('checkbox', { name: /Create invoice/ })).toBeChecked();
      expect(within(dialog).getByRole('checkbox', { name: /billing/ })).toBeChecked();
      expect(fetchSpy.mock.calls.some(([, init]) => init?.method === 'POST')).toBe(false);
    });

    it('a shared block shows where it is shared and who uses it', async () => {
      const drawer = await open(
        sharing({
          package: { slug: 'billing', name: 'Billing', ref: 'acme/billing@2', latestVersion: 2, revocationKind: null },
          usedByCount: 3,
          usedBy: ['Alpha', 'Beta'],
        }),
      );

      expect(await within(drawer).findByText('Shared as acme/billing@2')).toBeInTheDocument();
      expect(within(drawer).getByText("Used by 3 projects: Alpha, Beta and 1 more you can't open")).toBeInTheDocument();
      expect(within(drawer).getByRole('button', { name: 'Publish a new version' })).toBeEnabled();
    });

    it('a version already in the package is not offered for publishing again', async () => {
      const drawer = await open(
        sharing({
          package: { slug: 'billing', name: 'Billing', ref: 'acme/billing@2', latestVersion: 2, revocationKind: null },
          sharedThisVersion: true,
        }),
      );

      expect(await within(drawer).findByText('This version is already in acme/billing@2.')).toBeInTheDocument();
      expect(
        within(drawer).queryByRole('button', { name: /Share with your company|Publish a new version/ }),
      ).not.toBeInTheDocument();
    });

    it('Publish a new version keeps the rest of the package the previous version held', async () => {
      answerFetch({
        [SHOW]: shown({
          ...reviewed,
          sharing: sharing({
            package: {
              slug: 'billing',
              name: 'Billing',
              ref: 'acme/billing@1',
              latestVersion: 1,
              revocationKind: null,
              contents: {
                blocks: ['acme/get-invoice@1', 'acme/list-invoices@1'],
                connectors: ['billing'],
                workflows: [],
              },
            },
          }),
        }),
        'GET /company/projects/7/package_publications/new': {
          namespace: 'acme',
          connectors: [{ id: 9, name: 'billing', host: 'api.example.com', operations: 2 }],
          blocks: [
            { id: 30, label: 'Get invoice', ref: 'local/get-invoice@1' },
            { id: 31, label: 'Get invoice', ref: 'local/get-invoice@2' },
            { id: 32, label: 'List invoices', ref: 'local/list-invoices@1' },
          ],
          workflows: [],
          published: [{ slug: 'billing', latestVersion: 1 }],
        },
      });
      render({ definitions: [reviewed] }, { canPublish: true });
      await userEvent.click(screen.getByRole('button', { name: 'Details of Create invoice' }));
      const drawer = await screen.findByRole('dialog', { name: 'Review: Create invoice' });
      await userEvent.click(await within(drawer).findByRole('button', { name: 'Publish a new version' }));

      const dialog = await screen.findByRole('dialog', { name: 'Publish to company catalog' });
      expect(await within(dialog).findByRole('checkbox', { name: /List invoices/ })).toBeChecked();
      const [older, newer] = within(dialog).getAllByRole('checkbox', { name: /Get invoice/ });
      expect(older).not.toBeChecked();
      expect(newer).toBeChecked();
      expect(within(dialog).getByRole('checkbox', { name: /billing/ })).toBeChecked();
      expect(within(dialog).getByRole('textbox', { name: /Version/ })).toHaveValue('2');
      expect(within(dialog).getByRole('button', { name: 'Publish' })).toBeEnabled();
    });

    it('without permission the share button is disabled with the reason', async () => {
      const drawer = await open(sharing(), {}, { canPublish: false });

      expect(await within(drawer).findByRole('button', { name: 'Share with your company' })).toBeDisabled();
      expect(within(drawer).getByText("You can't publish this project's packages.")).toBeInTheDocument();
    });

    it('says how many projects use it when none of them can be opened', async () => {
      const drawer = await open(
        sharing({
          package: { slug: 'billing', name: 'Billing', ref: 'acme/billing@1', latestVersion: 1, revocationKind: null },
          sharedThisVersion: true,
          usedByCount: 2,
          usedBy: [],
        }),
      );

      expect(await within(drawer).findByText("Used by 2 projects (2 you can't open)")).toBeInTheDocument();
    });

    it('keeps where a revoked block was shared and says it was revoked', async () => {
      const drawer = await open(
        sharing({
          shareable: false,
          reason: "This block was revoked by its publisher, so it can't be shared again.",
          package: {
            slug: 'billing',
            name: 'Billing',
            ref: 'acme/billing@1',
            latestVersion: 1,
            revocationKind: 'revoked',
          },
          usedByCount: 1,
          usedBy: ['Alpha'],
        }),
      );

      expect(await within(drawer).findByText('Shared as acme/billing@1')).toBeInTheDocument();
      expect(within(drawer).getByText('That package was revoked by its publisher.')).toBeInTheDocument();
      expect(within(drawer).getByText('Used by 1 project: Alpha')).toBeInTheDocument();
      expect(
        within(drawer).queryByRole('button', { name: /Share with your company|Publish a new version/ }),
      ).not.toBeInTheDocument();
    });

    it("a block from a package shows why it can't be shared", async () => {
      const drawer = await open(
        sharing({ shareable: false, reason: 'Only a block made in this project can be shared.' }),
      );

      expect(await within(drawer).findByText('Only a block made in this project can be shared.')).toBeInTheDocument();
      expect(
        within(drawer).queryByRole('button', { name: /Share with your company|Publish a new version/ }),
      ).not.toBeInTheDocument();
    });
  });
});
