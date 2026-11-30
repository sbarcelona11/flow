import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import ShowPage from './ShowPage';

const item = (overrides: Record<string, unknown> = {}) => ({
  id: 1,
  kind: 'secret',
  ref: 'secret:SENTRY_TOKEN',
  status: 'pending',
  label: 'Add the secret SENTRY_TOKEN',
  detail: { name: 'SENTRY_TOKEN', description: 'Sentry auth token.' },
  ...overrides,
});

const props = (items: unknown[]) => ({
  project: { id: 5, name: 'Delivery' },
  install: { id: 9, name: 'Dev team SDLC', version: 3, setup: 'Connect GitHub first.' },
  items,
  repositories: [{ id: 2, fullName: 'acme/app' }],
  integrationsPath: '/company/projects/5/integrations',
  mcpServersPath: '/company/projects/5/mcp_servers',
});

const itemUrl = (id: number) => `/company/projects/5/template_installs/9/setup_items/${id}`;

const reviewerOptions = { users: [{ id: 12, name: 'Rita Reviewer' }], teams: [{ id: 3, name: 'Accounts' }] };

describe('Projects/TemplateInstalls/ShowPage', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('saves a secret from the checklist', async () => {
    renderAuthedPage(<ShowPage />, { props: props([item()]) });

    expect(screen.getByText('Connect GitHub first.')).toBeInTheDocument();
    await userEvent.type(screen.getByLabelText('Value for SENTRY_TOKEN'), 'tok-1');
    await userEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(router.patch).toHaveBeenCalledWith(
      itemUrl(1),
      { operation: 'add_secret', value: 'tok-1' },
      expect.anything(),
    );
  });

  it('activates a trigger and shows progress across items', async () => {
    renderAuthedPage(<ShowPage />, {
      props: props([
        item({
          id: 2,
          kind: 'trigger',
          ref: 'trigger:0',
          label: 'Activate the column trigger of delivery',
          detail: {},
        }),
        item({ id: 3, status: 'done' }),
      ]),
    });

    expect(screen.getByText('1 of 2 done')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Activate' }));

    expect(router.patch).toHaveBeenCalledWith(itemUrl(2), { operation: 'activate' }, expect.anything());
  });

  it('points an integration item at the integrations page', () => {
    renderAuthedPage(<ShowPage />, {
      props: props([item({ id: 4, kind: 'integration', label: 'Connect Github', detail: { provider: 'github' } })]),
    });

    expect(screen.getByRole('link', { name: 'Connect' })).toHaveAttribute('href', '/company/projects/5/integrations');
  });

  it('lets a person choose reviewers for an approval', async () => {
    renderAuthedPage(<ShowPage />, {
      props: {
        ...props([
          item({
            id: 6,
            kind: 'reviewers',
            ref: 'reviewers:44',
            label: 'Choose reviewers for Review (Account manager)',
            detail: { stepId: 44, stepName: 'Review', label: 'Account manager', required: true },
          }),
        ]),
        reviewerOptions,
      },
    });

    expect(screen.getByRole('button', { name: 'Save reviewers' })).toBeDisabled();
    await userEvent.click(screen.getByRole('combobox', { name: 'Who can decide' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Rita Reviewer' }));
    expect(screen.queryByRole('checkbox', { name: 'Email them when the approval opens' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Save reviewers' }));

    expect(router.patch).toHaveBeenCalledWith(
      itemUrl(6),
      { operation: 'set_reviewers', reviewers: [{ type: 'user', id: 12 }] },
      expect.anything(),
    );
  });

  it('offers Connect only with a path', async () => {
    const submit = vi.spyOn(HTMLFormElement.prototype, 'submit').mockImplementation(() => {});
    const connect = (id: number, detail: Record<string, unknown>) =>
      item({ id, kind: 'connect', ref: `connect:${id}`, label: `Connect App ${id}`, detail });
    renderAuthedPage(<ShowPage />, {
      props: props([
        connect(7, { connectorId: 7, name: 'App 7', connectPath: '/oauth/api_connectors/7/connect?return_to=%2Fback' }),
        connect(8, { connectorId: 8, name: 'App 8' }),
      ]),
    });

    expect(screen.getAllByRole('button', { name: 'Connect' })).toHaveLength(1);
    expect(screen.getAllByText('Ask someone who manages connectors to connect it')).toHaveLength(1);
    await userEvent.click(screen.getByRole('button', { name: 'Connect' }));

    const form = submit.mock.contexts[0] as HTMLFormElement;
    expect(form.getAttribute('action')).toBe('/oauth/api_connectors/7/connect?return_to=%2Fback');
  });

  it('links a review item to its page by the camel-cased reviewPath the page receives', () => {
    renderAuthedPage(<ShowPage />, {
      props: props([
        item({
          id: 9,
          kind: 'review',
          ref: 'review:9',
          label: 'Review the server',
          detail: { reviewPath: '/company/acme/mcp_servers?review=9' },
        }),
      ]),
    });

    expect(screen.getByRole('link', { name: 'Review' })).toHaveAttribute('href', '/company/acme/mcp_servers?review=9');
  });

  it('offers no Dismiss on a connection or a required reviewers item, only on an optional one', () => {
    const reviewers = (id: number, required: boolean) =>
      item({
        id,
        kind: 'reviewers',
        ref: `reviewers:${id}`,
        label: `Choose reviewers ${id}`,
        detail: { stepName: 'Review', label: 'Account manager', required },
      });
    renderAuthedPage(<ShowPage />, {
      props: {
        ...props([
          item({ id: 10, kind: 'connect', ref: 'connect:1', label: 'Connect App', detail: { connectorId: 1 } }),
          reviewers(11, true),
          reviewers(12, false),
        ]),
        reviewerOptions,
      },
    });

    expect(screen.getAllByRole('button', { name: 'Dismiss' })).toHaveLength(1);
  });

  it('opens links in the setup notes in a new tab', () => {
    const base = props([]);
    renderAuthedPage(<ShowPage />, {
      props: { ...base, install: { ...base.install, setup: 'Create a [Sentry token](https://sentry.io/settings/).' } },
    });

    expect(screen.getByRole('link', { name: 'Sentry token' })).toHaveAttribute('target', '_blank');
  });

  it('renders a table in the setup notes', () => {
    const base = props([]);
    renderAuthedPage(<ShowPage />, {
      props: {
        ...base,
        install: { ...base.install, setup: '| Item | Set it when |\n|---|---|\n| `SPEC_PATH` | you keep a spec |' },
      },
    });

    expect(screen.getByRole('columnheader', { name: 'Set it when' })).toBeInTheDocument();
    expect(screen.getByRole('cell', { name: 'SPEC_PATH' })).toBeInTheDocument();
  });

  it('lists what the install waits for and approves every row in one post, with the digests it showed', async () => {
    const review = [
      {
        type: 'ApiConnector',
        id: 11,
        digest: 'd-c',
        package: 'acme/acme-api@1',
        name: 'Acme',
        host: 'api.example.com',
        authType: 'bearer',
        secretBindings: ['ACME_TOKEN → api.example.com'],
      },
      {
        type: 'ApiOperation',
        id: 12,
        digest: 'd-o',
        package: 'acme/acme-api@1',
        name: 'create_invoice',
        connector: 'Acme',
        label: 'POST /clients/{client_id}/invoices',
        effect: 'write',
        costCents: 2,
        unitCostCents: 10,
        quantityPath: 'body.duration_seconds',
      },
      {
        type: 'ModuleDefinition',
        id: 13,
        digest: 'd-m',
        package: 'acme/acme-api@1',
        name: 'List Acme clients',
        ref: 'acme/list-clients@1',
        kind: 'block',
        effect: 'read',
      },
    ];
    renderAuthedPage(<ShowPage />, {
      props: {
        ...props([]),
        waitingForReview: { connectors: 1, operations: 1, modules: 1 },
        review,
        reviewError: null,
        reviewPaths: {
          connectors: '/company/projects/5/api_connectors',
          modules: '/company/projects/5/module_definitions',
        },
      },
    });

    expect(
      screen.getByRole('heading', { name: 'Waiting for review: 1 connector, 1 operation, 1 block or type' }),
    ).toBeInTheDocument();
    expect(screen.getByText(/From package acme\/acme-api@1/)).toBeInTheDocument();
    expect(screen.getByText('ACME_TOKEN → api.example.com')).toBeInTheDocument();
    expect(screen.getByText('$0.10 per body.duration_seconds (estimated before it is sent)')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Review in Connectors → REST APIs' })).toHaveAttribute(
      'href',
      '/company/projects/5/api_connectors',
    );
    await userEvent.click(screen.getByRole('button', { name: 'Approve all and enable' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/5/template_installs/9/approve',
      {
        digests: [
          { type: 'ApiConnector', id: 11, digest: 'd-c' },
          { type: 'ApiOperation', id: 12, digest: 'd-o' },
          { type: 'ModuleDefinition', id: 13, digest: 'd-m' },
        ],
      },
      expect.anything(),
    );
  });

  it('offers a newer version of the package with a link to its upgrade page', () => {
    renderAuthedPage(<ShowPage />, {
      props: {
        ...props([]),
        update: {
          version: 2,
          ref: 'acme/px-api@2',
          path: '/company/projects/5/template_installs/9/upgrade/new?version=2',
        },
      },
    });

    expect(screen.getByText('Update available: version 2')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Review the update' })).toHaveAttribute(
      'href',
      '/company/projects/5/template_installs/9/upgrade/new?version=2',
    );
  });

  it('shows no update notice when none is available', () => {
    renderAuthedPage(<ShowPage />, { props: { ...props([]), update: null } });

    expect(screen.queryByText(/Update available/)).not.toBeInTheDocument();
  });

  it('says the package was revoked, with the reason as one plain line', () => {
    renderAuthedPage(<ShowPage />, {
      props: { ...props([]), revocation: { kind: 'revoked', reason: 'leaks\ndata\u202e → evil.example' } },
    });

    expect(screen.getByText('Revoked by its publisher')).toBeInTheDocument();
    expect(screen.getByText(/^leaks data - evil\.example\./)).toBeInTheDocument();
    expect(screen.getByText(/connectors and blocks are disabled/)).toBeInTheDocument();
  });

  it('says a withdrawn package keeps working', () => {
    renderAuthedPage(<ShowPage />, { props: { ...props([]), revocation: { kind: 'withdrawn', reason: 'moved' } } });

    expect(screen.getByText('Withdrawn by its publisher')).toBeInTheDocument();
    expect(screen.getByText(/It keeps working/)).toBeInTheDocument();
  });

  it('lists what blocks the uninstall and offers no button while anything uses it', () => {
    renderAuthedPage(<ShowPage />, {
      props: {
        ...props([]),
        uninstall: {
          uninstalledAt: null,
          canUninstall: true,
          blockers: [
            {
              workflow: { id: 3, name: 'Weekly' },
              step: { id: 4, name: 'List' },
              what: 'uses block acme/list-items@1',
            },
            { workflow: null, step: null, what: 'acme/report@1 depends on it' },
          ],
        },
      },
    });

    expect(screen.getByText('Weekly · List uses block acme/list-items@1')).toBeInTheDocument();
    expect(screen.getByText('acme/report@1 depends on it')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Uninstall' })).not.toBeInTheDocument();
  });

  it('uninstalls after a confirmation', async () => {
    renderAuthedPage(<ShowPage />, {
      props: { ...props([]), uninstall: { uninstalledAt: null, canUninstall: true, blockers: [] } },
    });

    await userEvent.click(screen.getByRole('button', { name: 'Uninstall' }));
    await userEvent.click(screen.getByRole('button', { name: 'Yes, uninstall' }));

    expect(router.delete).toHaveBeenCalledWith('/company/projects/5/template_installs/9', expect.anything());
  });

  it('shows a removed install as removed, with nothing to uninstall', () => {
    renderAuthedPage(<ShowPage />, {
      props: { ...props([]), uninstall: { uninstalledAt: '2026-11-20T10:00:00Z', canUninstall: true, blockers: [] } },
    });

    expect(screen.getByText(/This package was uninstalled/)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Uninstall' })).not.toBeInTheDocument();
  });
});
