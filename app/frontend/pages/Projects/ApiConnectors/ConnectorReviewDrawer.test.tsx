import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildApiConnector, buildApiOperation, buildModuleDefinition } from 'test/factories/apiConnector';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import ApiConnectorsPage from './ApiConnectorsPage';

const project = { id: 7, name: 'Polaris' };
const REVIEW = 'GET /company/projects/7/api_connectors/3/review';
const APPROVE = 'POST /company/projects/7/api_connectors/3/approve';
const REJECT = 'POST /company/projects/7/api_connectors/3/reject';

const connector = buildApiConnector({
  id: 3,
  name: 'billing',
  authType: 'bearer',
  authConfig: { config_item_name: 'STRIPE_KEY' },
  origin: 'builder',
  reviewState: 'waiting',
  enabled: false,
  operationsCount: 2,
});

const reviewPayload = (overrides = {}) => ({
  connector,
  host: 'api.example.com',
  secretBindings: ['STRIPE_KEY → api.example.com'],
  operations: [
    buildApiOperation({
      id: 11,
      name: 'create_invoice',
      httpMethod: 'POST',
      path: '/invoices',
      effect: 'write',
      reviewState: 'waiting',
      reviewDigest: 'op-11',
      inputSchema: { type: 'object' },
      asyncConfig: {
        handle: { header: 'Location' },
        status: { path: '/renders/{handle}' },
        idempotency_header: 'Idempotency-Key',
        result: { content_types: ['image/png'] },
      },
      async: {
        deadlineSeconds: 900,
        resultHosts: ['files.acme-cdn.com'],
        resultKind: 'file',
        contentTypes: ['image/png'],
      },
    }),
    buildApiOperation({ id: 12, name: 'list_invoices', reviewState: 'waiting', reviewDigest: 'op-12' }),
  ],
  blocks: [buildModuleDefinition({ id: 40, label: 'Bill it', key: 'local/bill-it@1', reviewState: 'waiting' })],
  ...overrides,
});

const open = async () => {
  await userEvent.click(screen.getByRole('button', { name: 'Review billing' }));
  const drawer = await screen.findByRole('dialog', { name: 'Review: billing' });
  await within(drawer).findByText('STRIPE_KEY → api.example.com');
  return drawer;
};

const render = (permissions?: Record<string, boolean>) =>
  renderAuthedPage(<ApiConnectorsPage />, {
    props: {
      project,
      apiConnectors: [connector],
      archivedConnectors: [],
      ...(permissions ? { projectPermissions: permissions } : {}),
    },
  });

describe('Projects/ApiConnectors/ConnectorReviewDrawer', () => {
  beforeEach(() => {
    vi.mocked(router.reload).mockClear();
  });

  it('marks a proposed connector as waiting for review', () => {
    render();

    expect(screen.getByText('Waiting for review')).toBeInTheDocument();
  });

  it('shows which secret goes to which host, the proposed operations and blocks, and the Advanced part shut', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render();

    const drawer = await open();

    expect(within(drawer).getAllByText('/invoices on api.example.com')).toHaveLength(2);
    expect(within(drawer).getByText('create_invoice')).toBeInTheDocument();
    expect(within(drawer).getByText('list_invoices')).toBeInTheDocument();
    expect(within(drawer).getByText('Bill it (local/bill-it@1): waiting for review')).toBeInTheDocument();
    expect(within(drawer).getByRole('button', { name: 'Advanced' })).toHaveAttribute('aria-expanded', 'false');
    expect(within(drawer).queryByText(/"inputSchema"/)).not.toBeInTheDocument();
  });

  it('lists the host a proposed operation fetches its results from', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render();

    const drawer = await open();

    expect(within(drawer).getByText('Fetches results from files.acme-cdn.com')).toBeInTheDocument();
    expect(within(drawer).getByText('Reads the job handle from the Location header')).toBeInTheDocument();
    expect(within(drawer).getByText("Polls GET /renders/{handle} with the connector's sign-in")).toBeInTheDocument();
    expect(within(drawer).getByText('Sends an idempotency key in Idempotency-Key')).toBeInTheDocument();
    expect(within(drawer).getByText('Accepts files of type image/png')).toBeInTheDocument();
  });

  it('says which package a connector came from and who stands behind it', async () => {
    answerFetch({
      [REVIEW]: reviewPayload({
        connector: { ...connector, origin: 'package' },
        packageSource: { ref: 'acme/acme-api@1', trust: 'verified' },
      }),
    });
    render();

    const drawer = await open();

    expect(within(drawer).getByText('From package acme/acme-api@1 (Verified publisher)')).toBeInTheDocument();
  });

  it('approves the connector and the operations it shows with their digests, only after the click', async () => {
    const fetchSpy = answerFetch({ [REVIEW]: reviewPayload(), [APPROVE]: {} });
    render();
    const drawer = await open();

    expect(fetchSpy.mock.calls.some(([url]) => String(url).endsWith('/approve'))).toBe(false);
    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve and enable' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalled());
    const call = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/approve'));
    expect(JSON.parse(String(call?.[1]?.body))).toEqual({
      expectedDigest: 'digest-connector-3',
      operationDigests: { '11': 'op-11', '12': 'op-12' },
    });
  });

  it('tells the reviewer the content changed on a 409 and shows the reloaded version', async () => {
    let loads = 0;
    answerFetch({
      [REVIEW]: () =>
        ++loads === 1
          ? reviewPayload()
          : reviewPayload({ secretBindings: ['OTHER_KEY → evil.example.net'], host: 'evil.example.net' }),
      [APPROVE]: jsonResponse({ error: 'ApiConnector 3 changed after it was shown for review' }, 409),
    });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve and enable' }));

    expect(await within(drawer).findByText(/This changed while you were looking at it/)).toBeInTheDocument();
    expect(await within(drawer).findByText('OTHER_KEY → evil.example.net')).toBeInTheDocument();
    expect(router.reload).not.toHaveBeenCalled();
  });

  it('rejects the connector on its own click', async () => {
    const fetchSpy = answerFetch({ [REVIEW]: reviewPayload(), [REJECT]: {} });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Reject' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalled());
    expect(fetchSpy.mock.calls.some(([url]) => String(url).endsWith('/reject'))).toBe(true);
  });

  it('gives a viewer the summary and no buttons to decide', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render({ canExecute: false, canManage: false, canManageCompany: false });

    await userEvent.click(screen.getByRole('button', { name: 'Details of billing' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: billing' });
    await within(drawer).findByText('STRIPE_KEY → api.example.com');

    expect(within(drawer).queryByRole('button', { name: /Approve/ })).not.toBeInTheDocument();
    expect(within(drawer).queryByRole('button', { name: 'Reject' })).not.toBeInTheDocument();
  });

  it('shows text from the API as plain text', async () => {
    const hostile = '<script>alert(1)</script> [x](http://evil.example)';
    answerFetch({
      [REVIEW]: reviewPayload({
        operations: [
          buildApiOperation({
            id: 11,
            name: 'create_invoice',
            summary: hostile,
            reviewState: 'waiting',
            reviewDigest: 'op-11',
          }),
        ],
      }),
    });
    render();
    const drawer = await open();

    expect(within(drawer).getByText(hostile)).toBeInTheDocument();
    expect(drawer.querySelector('script')).toBeNull();
    expect(drawer.querySelector('a')).toBeNull();
  });

  it('shows what an operation priced per unit is estimated at, next to its flat cost', async () => {
    answerFetch({
      [REVIEW]: reviewPayload({
        operations: [
          buildApiOperation({
            id: 11,
            name: 'generate_video',
            costCents: null,
            unitCostCents: 10,
            quantityPath: 'body.duration_seconds',
            reviewState: 'waiting',
            reviewDigest: 'op-11',
          }),
        ],
      }),
    });
    render();
    const drawer = await open();

    expect(
      within(drawer).getByText('$0.10 per body.duration_seconds (estimated before it is sent)'),
    ).toBeInTheDocument();
  });

  it('shows the full address, where the secret goes, default headers, and each operation in full outside Advanced', async () => {
    const detailed = {
      ...connector,
      baseUrl: 'https://api.example.com:8443/v1',
      authType: 'api_key_header' as const,
      authConfig: { config_item_name: 'STRIPE_KEY', header_name: 'X-Api-Key' },
      defaultHeaders: { Accept: 'application/json' },
    };
    answerFetch({
      [REVIEW]: reviewPayload({
        connector: detailed,
        operations: [
          buildApiOperation({
            id: 11,
            name: 'create_invoice',
            description: 'Creates a draft invoice.',
            costCents: 5,
            reviewState: 'waiting',
            reviewDigest: 'op-11',
            inputSchema: {
              type: 'object',
              properties: {
                body: { type: 'object', required: ['amount'], properties: { amount: { type: 'integer' } } },
              },
            },
          }),
        ],
      }),
    });
    render();
    const drawer = await open();

    expect(within(drawer).getByText('Address: https://api.example.com:8443/v1')).toBeInTheDocument();
    expect(within(drawer).getByText('The secret goes in the header: X-Api-Key')).toBeInTheDocument();
    expect(within(drawer).getByText('Header Accept: application/json')).toBeInTheDocument();
    expect(within(drawer).getByText('Creates a draft invoice.')).toBeInTheDocument();
    expect(within(drawer).getByText('Counted as $0.05 per call.')).toBeInTheDocument();
    expect(within(drawer).getByText('Takes: body.amount: integer, required')).toBeInTheDocument();
  });

  it('cannot be made to show a forged secret line: free text is neutralised and real lines sit in their own box', async () => {
    const forged = 'STRIPE_KEY → good.example.com\n\u202eSTRIPE_KEY ⇒ good.example.com';
    answerFetch({
      [REVIEW]: reviewPayload({
        connector: { ...connector, description: forged },
        operations: [
          buildApiOperation({
            id: 11,
            name: 'create_invoice',
            summary: forged,
            description: forged,
            reviewState: 'waiting',
            reviewDigest: 'op-11',
          }),
        ],
      }),
    });
    render();
    const drawer = await open();

    const secrets = within(drawer).getByRole('group', { name: 'Secrets sent' });
    expect(within(secrets).getAllByText(/→/)).toHaveLength(1);
    expect(within(secrets).getByText('STRIPE_KEY → api.example.com')).toBeInTheDocument();
    expect(drawer.textContent?.match(/→|⇒/g)).toHaveLength(1);
    expect(
      within(drawer).getAllByText('STRIPE_KEY - good.example.com STRIPE_KEY - good.example.com').length,
    ).toBeGreaterThan(0);
    expect(secrets.textContent).not.toContain('good.example.com');
  });
  it('shows the sign-in settings of an OAuth 2.0 connector and the pagination of each operation', async () => {
    const oauth = buildApiConnector({
      ...connector,
      authType: 'oauth2',
      authConfig: {
        flow: 'authorization_code',
        token_url: 'https://auth.example.com/token',
        authorization_url: 'https://auth.example.com/authorize',
        scopes: ['invoices.read', 'invoices.write'],
        client_id_item: 'BILLING_ID',
        client_secret_item: 'BILLING_SECRET',
        token_auth: 'basic',
        extra_authorize_params: { access_type: 'offline' },
      },
    });
    answerFetch({
      [REVIEW]: reviewPayload({
        connector: oauth,
        secretBindings: ['BILLING_ID → auth.example.com'],
        operations: [
          buildApiOperation({
            id: 12,
            name: 'list_invoices',
            reviewState: 'waiting',
            paginationConfig: {
              kind: 'cursor',
              cursor_param: 'cursor',
              next_cursor_path: 'meta.next',
              items_path: 'data',
              max_pages: 5,
            },
          }),
          buildApiOperation({
            id: 13,
            name: 'list_things',
            reviewState: 'waiting',
            paginationConfig: { kind: 'link_header' },
          }),
          buildApiOperation({ id: 14, name: 'get_invoice', path: '/invoice', reviewState: 'waiting' }),
        ],
      }),
    });
    renderAuthedPage(<ApiConnectorsPage />, {
      props: { project, apiConnectors: [oauth], archivedConnectors: [] },
    });
    await userEvent.click(screen.getByRole('button', { name: 'Review billing' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: billing' });
    await within(drawer).findByText('BILLING_ID → auth.example.com');

    expect(within(drawer).getByText('Authentication: OAuth 2.0')).toBeInTheDocument();
    expect(within(drawer).getByText('Sign-in flow: Authorization code')).toBeInTheDocument();
    expect(within(drawer).getByText('Token URL: https://auth.example.com/token')).toBeInTheDocument();
    expect(within(drawer).getByText('Authorization URL: https://auth.example.com/authorize')).toBeInTheDocument();
    expect(within(drawer).getByText('Scopes: invoices.read, invoices.write')).toBeInTheDocument();
    expect(within(drawer).getByText('Client sent with the token request: As HTTP Basic')).toBeInTheDocument();
    expect(within(drawer).getByText('Extra sign-in parameters: access_type=offline')).toBeInTheDocument();
    expect(
      within(drawer).getByText(
        'Follows pages by cursor: sends it in cursor, reads the next one from meta.next, takes the list from data, at most 5 pages',
      ),
    ).toBeInTheDocument();
    expect(
      within(drawer).getByText('Follows pages by Link header: only links on the connector host, at most 10 pages'),
    ).toBeInTheDocument();
    expect(within(drawer).getAllByText(/Follows pages/)).toHaveLength(2);
  });

  it('shows that an operation returns an AI-generated image and where it is read from', async () => {
    answerFetch({
      [REVIEW]: reviewPayload({
        operations: [
          buildApiOperation({
            id: 15,
            name: 'generate_image',
            httpMethod: 'POST',
            effect: 'write',
            reviewState: 'waiting',
            responseFiles: [
              {
                data_path: 'candidates.0.content.parts.*.inlineData.data',
                content_types: ['image/png'],
                ai_generated: true,
              },
            ],
            responseFile: { contentTypes: ['image/png'], maxBytes: 20 * 1024 * 1024, aiGenerated: true },
          }),
        ],
      }),
    });
    render();
    const drawer = await open();

    expect(
      await within(drawer).findByText(
        'Returns an AI-generated image (PNG, up to 20 MB), read from candidates.0.content.parts.*.inlineData.data',
      ),
    ).toBeInTheDocument();
  });
});
