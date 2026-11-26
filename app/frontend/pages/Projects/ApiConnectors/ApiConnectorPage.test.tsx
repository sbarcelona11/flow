import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildApiConnector, buildApiOperation } from 'test/factories/apiConnector';
import { answerFetch } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { postNavigate } from 'shared/lib/postNavigate';

import ApiConnectorPage from './ApiConnectorPage';

vi.mock('shared/lib/postNavigate', () => ({ postNavigate: vi.fn() }));

const REDIRECT_URI = 'https://flow.example.com/oauth/callback';
const OAUTH_TEST = 'POST /company/projects/7/api_connectors/3/oauth_test';

const oauthConnector = (overrides: Parameters<typeof buildApiConnector>[0] = {}) =>
  buildApiConnector({
    id: 3,
    authType: 'oauth2',
    authConfig: {
      flow: 'authorization_code',
      token_url: 'https://auth.example.com/token',
      authorization_url: 'https://auth.example.com/authorize',
      scopes: ['invoices.read', 'invoices.write'],
      client_id_item: 'BILLING_ID',
      client_secret_item: 'BILLING_SECRET',
      token_auth: 'basic',
      scope_separator: ',',
      extra_authorize_params: { access_type: 'offline' },
    },
    ...overrides,
  });

const renderOauth = (connector = oauthConnector(), operations = [buildApiOperation()]) =>
  renderAuthedPage(<ApiConnectorPage />, {
    props: {
      project,
      apiConnector: connector,
      operations,
      configItemNames: ['BILLING_ID', 'BILLING_SECRET'],
      oauthRedirectUri: REDIRECT_URI,
    },
  });

const project = { id: 7, name: 'Polaris' };
const PREVIEW = 'POST /company/projects/7/api_connector_imports/preview';

async function choose(label: string, option: string) {
  await userEvent.click(screen.getByRole('combobox', { name: label }));
  await userEvent.click(await screen.findByRole('option', { name: option }));
}

describe('Projects/ApiConnectors/ApiConnectorPage', () => {
  beforeEach(() => {
    vi.mocked(router.post).mockClear();
    vi.mocked(router.patch).mockClear();
  });

  it('creates a connector with bearer auth from a Config Item', async () => {
    renderAuthedPage(<ApiConnectorPage />, {
      props: { project, apiConnector: null, operations: [], configItemNames: ['BILLING_TOKEN', 'OTHER'] },
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'billing');
    await userEvent.type(screen.getByRole('textbox', { name: 'Base URL' }), 'https://api.example.com');
    await choose('Authentication', 'Bearer token');
    await choose('Config Item', 'BILLING_TOKEN');
    await userEvent.click(screen.getByRole('button', { name: 'Create connector' }));

    await waitFor(() =>
      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors',
        {
          apiConnector: expect.objectContaining({
            name: 'billing',
            baseUrl: 'https://api.example.com',
            authType: 'bearer',
            authConfig: { config_item_name: 'BILLING_TOKEN' },
          }),
        },
        expect.any(Object),
      ),
    );
  });

  it('shows a server refusal under the field it names', async () => {
    vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => {
      (options as { onError?: (e: Record<string, string>) => void }).onError?.({
        base_url: 'must use https',
      });
    });
    renderAuthedPage(<ApiConnectorPage />, {
      props: { project, apiConnector: null, operations: [], configItemNames: [] },
    });

    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'billing');
    await userEvent.type(screen.getByRole('textbox', { name: 'Base URL' }), 'http://api.example.com');
    await userEvent.click(screen.getByRole('button', { name: 'Create connector' }));

    expect(await screen.findByText('must use https')).toBeInTheDocument();
  });

  describe('operations', () => {
    const edit = (operations = [buildApiOperation()]) =>
      renderAuthedPage(<ApiConnectorPage />, {
        props: { project, apiConnector: buildApiConnector({ id: 3 }), operations, configItemNames: [] },
      });

    it('lists the operations with method, path and effect', () => {
      edit();

      expect(screen.getByText('list_invoices')).toBeInTheDocument();
      expect(screen.getByText('/invoices')).toBeInTheDocument();
      expect(screen.getByText('GET')).toBeInTheDocument();
    });

    it('the effect select starts at write for a POST', async () => {
      edit([]);
      await userEvent.click(screen.getByRole('button', { name: 'Add operation' }));
      const dialog = await screen.findByRole('dialog');

      expect(within(dialog).getByRole('combobox', { name: 'Effect' })).toHaveValue('Read');
      await userEvent.click(within(dialog).getByRole('combobox', { name: 'Method' }));
      await userEvent.click(await screen.findByRole('option', { name: 'POST' }));

      expect(within(dialog).getByRole('combobox', { name: 'Effect' })).toHaveValue('Write');
      await userEvent.click(within(dialog).getByRole('combobox', { name: 'Effect' }));
      expect(screen.queryByRole('option', { name: 'Read' })).not.toBeInTheDocument();
      expect(screen.getByRole('option', { name: 'Irreversible' })).toBeInTheDocument();
    });

    it('prefills the three parameter groups and saves the schema as written', async () => {
      edit([]);
      await userEvent.click(screen.getByRole('button', { name: 'Add operation' }));
      const dialog = await screen.findByRole('dialog');

      const editor = within(dialog).getByRole('textbox', { name: 'Parameters' });
      const prefilled = JSON.parse((editor as HTMLTextAreaElement).value) as { properties: Record<string, unknown> };
      expect(Object.keys(prefilled.properties)).toEqual(['path', 'query', 'body']);

      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Name' }), 'list_things');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Path' }), '/things');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Add operation' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3/api_operations',
        {
          apiOperation: expect.objectContaining({
            name: 'list_things',
            httpMethod: 'GET',
            path: '/things',
            effect: 'read',
            inputSchema: prefilled,
          }),
        },
        expect.any(Object),
      );
    });

    it('saves the cost per call as integer cents from a dollar input', async () => {
      edit([]);
      await userEvent.click(screen.getByRole('button', { name: 'Add operation' }));
      const dialog = await screen.findByRole('dialog');

      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Name' }), 'make_thing');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Path' }), '/things');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Cost per call (USD)' }), '0.29');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Add operation' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3/api_operations',
        { apiOperation: expect.objectContaining({ costCents: 29 }) },
        expect.any(Object),
      );
    });

    it('sends null when the cost is empty and shows a stored cost in dollars', async () => {
      edit([buildApiOperation({ costCents: 40 })]);
      await userEvent.click(screen.getByRole('button', { name: 'Edit list_invoices' }));
      const dialog = await screen.findByRole('dialog');
      const field = within(dialog).getByRole('textbox', { name: 'Cost per call (USD)' });

      expect(field).toHaveValue('$0.40');
      await userEvent.clear(field);
      await userEvent.click(within(dialog).getByRole('button', { name: 'Save operation' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3/api_operations/11',
        { apiOperation: expect.objectContaining({ costCents: null }) },
        expect.any(Object),
      );
    });

    it('shows invalid parameters JSON inline and does not save', async () => {
      edit([]);
      await userEvent.click(screen.getByRole('button', { name: 'Add operation' }));
      const dialog = await screen.findByRole('dialog');

      const editor = within(dialog).getByRole('textbox', { name: 'Parameters' });
      await userEvent.clear(editor);
      await userEvent.type(editor, '{{ nope');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Name' }), 'x');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Path' }), '/x');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Add operation' }));

      expect(within(dialog).getByText(/Parameters are not valid JSON/)).toBeInTheDocument();
      expect(router.post).not.toHaveBeenCalled();
    });
  });

  describe('import', () => {
    const DRAFTS = [
      {
        name: 'list_things',
        http_method: 'GET',
        path: '/things',
        summary: null,
        description: null,
        effect: 'read',
        input_schema: { type: 'object', properties: {} },
      },
      {
        name: 'make_thing',
        http_method: 'POST',
        path: '/things',
        summary: null,
        description: null,
        effect: 'write',
        input_schema: { type: 'object', properties: {} },
      },
    ];

    const open = async () => {
      renderAuthedPage(<ApiConnectorPage />, {
        props: { project, apiConnector: buildApiConnector({ id: 3 }), operations: [], configItemNames: [] },
      });
      await userEvent.click(screen.getByRole('button', { name: 'Import operations' }));
      return screen.findByRole('dialog');
    };

    it('import preview shows warnings and imports the checked operations', async () => {
      let imported: { drafts: unknown[] } | null = null;
      answerFetch({
        [PREVIEW]: { base_url: 'https://api.example.com', drafts: DRAFTS, warnings: ['2 operations skipped'] },
        'POST /company/projects/7/api_connectors/3/api_connector_imports': (init?: RequestInit) => {
          imported = JSON.parse(String(init?.body)) as { drafts: unknown[] };
          return {};
        },
      });
      const dialog = await open();

      await userEvent.type(within(dialog).getByRole('textbox', { name: 'OpenAPI URL' }), 'https://x.test/openapi.json');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Preview' }));

      expect(await within(dialog).findByText('2 operations skipped')).toBeInTheDocument();
      const list = within(dialog).getByRole('checkbox', { name: /list_things/ });
      expect(list).toBeChecked();
      await userEvent.click(within(dialog).getByRole('checkbox', { name: /make_thing/ }));

      await userEvent.click(within(dialog).getByRole('button', { name: 'Import selected (1)' }));

      await waitFor(() => expect(imported).not.toBeNull());
      expect(imported!.drafts).toEqual([DRAFTS[0]]);
    });

    it('shows the refusal next to the draft it names', async () => {
      answerFetch({
        [PREVIEW]: { base_url: 'https://api.example.com', drafts: DRAFTS, warnings: [] },
        'POST /company/projects/7/api_connectors/3/api_connector_imports': new Response(
          JSON.stringify({ errors: { '1': ['Name has already been taken'] } }),
          { status: 422, headers: { 'Content-Type': 'application/json' } },
        ),
      });
      const dialog = await open();

      await userEvent.type(within(dialog).getByRole('textbox', { name: 'OpenAPI URL' }), 'https://x.test/o.json');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Preview' }));
      await userEvent.click(await within(dialog).findByRole('button', { name: 'Import selected (2)' }));

      expect(await within(dialog).findByText('Name has already been taken')).toBeInTheDocument();
    });

    it('a cURL import never shows the pasted token', async () => {
      answerFetch({
        [PREVIEW]: {
          base_url: 'https://api.example.com',
          drafts: [DRAFTS[1]],
          warnings: ['The Authorization header was not imported. Choose a Config Item for it instead.'],
        },
      });
      const dialog = await open();

      await userEvent.click(within(dialog).getByRole('tab', { name: 'cURL' }));
      await userEvent.click(within(dialog).getByRole('textbox', { name: 'cURL command' }));
      await userEvent.paste("curl -X POST https://api.example.com/things -H 'Authorization: Bearer sk-live-SECRET'");
      await userEvent.click(within(dialog).getByRole('button', { name: 'Preview' }));

      expect(await within(dialog).findByRole('checkbox', { name: /make_thing/ })).toBeInTheDocument();
      expect(screen.queryByText(/sk-live-SECRET/)).not.toBeInTheDocument();
      expect(screen.queryByDisplayValue(/sk-live-SECRET/)).not.toBeInTheDocument();
    });

    it('shows the server reason when the source cannot be read', async () => {
      answerFetch({
        [PREVIEW]: new Response(JSON.stringify({ error: 'That is not an OpenAPI document.' }), {
          status: 422,
          headers: { 'Content-Type': 'application/json' },
        }),
      });
      const dialog = await open();

      await userEvent.type(within(dialog).getByRole('textbox', { name: 'OpenAPI URL' }), 'https://x.test/o.json');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Preview' }));

      expect(await within(dialog).findByText('That is not an OpenAPI document.')).toBeInTheDocument();
    });
  });

  it('offers the previewed base URL on a connector that has none yet', async () => {
    answerFetch({
      [PREVIEW]: { base_url: 'https://api.example.com', drafts: [], warnings: [] },
    });
    renderAuthedPage(<ApiConnectorPage />, {
      props: { project, apiConnector: null, operations: [], configItemNames: [] },
    });

    await userEvent.click(screen.getByRole('button', { name: 'Detect from OpenAPI or cURL' }));
    const dialog = await screen.findByRole('dialog');
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'OpenAPI URL' }), 'https://x.test/o.json');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Preview' }));
    await userEvent.click(await within(dialog).findByRole('button', { name: 'Use https://api.example.com' }));

    await waitFor(() => expect(screen.queryByRole('dialog')).not.toBeInTheDocument());
    expect(screen.getByRole('textbox', { name: 'Base URL' })).toHaveValue('https://api.example.com');
  });

  describe('Try it', () => {
    const TEST_CALL = 'POST /company/projects/7/api_connectors/3/api_operations/11/test_call';

    it('offers a test only for an enabled, reviewed read operation', () => {
      renderAuthedPage(<ApiConnectorPage />, {
        props: {
          project,
          apiConnector: buildApiConnector({ id: 3 }),
          operations: [
            buildApiOperation({ id: 11, name: 'list_invoices' }),
            buildApiOperation({ id: 12, name: 'create_invoice', effect: 'write', httpMethod: 'POST' }),
            buildApiOperation({ id: 13, name: 'waiting_read', reviewState: 'waiting', enabled: false }),
          ],
          configItemNames: [],
        },
      });

      expect(screen.getByRole('button', { name: 'Try list_invoices' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Try create_invoice' })).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Try waiting_read' })).not.toBeInTheDocument();
    });

    it('does not offer a test on a connector nobody reviewed', () => {
      renderAuthedPage(<ApiConnectorPage />, {
        props: {
          project,
          apiConnector: buildApiConnector({ id: 3, reviewState: 'waiting', enabled: false }),
          operations: [buildApiOperation({ id: 11 })],
          configItemNames: [],
        },
      });

      expect(screen.queryByRole('button', { name: 'Try list_invoices' })).not.toBeInTheDocument();
    });

    it('sends the request and shows the preview', async () => {
      answerFetch({ [TEST_CALL]: { ok: true, status: 200, preview: '{"ok":true}', truncated: false, error: null } });
      renderAuthedPage(<ApiConnectorPage />, {
        props: {
          project,
          apiConnector: buildApiConnector({ id: 3 }),
          operations: [buildApiOperation({ id: 11 })],
          configItemNames: [],
        },
      });

      await userEvent.click(screen.getByRole('button', { name: 'Try list_invoices' }));
      await userEvent.click(await screen.findByRole('button', { name: 'Send a test request' }));

      expect(await screen.findByText('Status 200')).toBeInTheDocument();
      expect(screen.getByText('{"ok":true}')).toBeInTheDocument();
    });
  });
  describe('OAuth 2.0', () => {
    it('not connected shows Connect', async () => {
      vi.mocked(postNavigate).mockClear();
      renderOauth(
        oauthConnector({
          oauthConnection: {
            state: 'not_connected',
            flow: 'authorization_code',
            connectedBy: null,
            connectedAt: null,
            expiresAt: null,
            lastError: null,
          },
        }),
      );
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });

      expect(within(panel).getByText('Not connected')).toBeInTheDocument();
      expect(within(panel).getByText(`Redirect URI to register at the provider: ${REDIRECT_URI}`)).toBeInTheDocument();
      expect(within(panel).getByRole('button', { name: 'Copy redirect URI' })).toBeInTheDocument();

      await userEvent.click(within(panel).getByRole('button', { name: 'Connect' }));

      expect(postNavigate).toHaveBeenCalledWith('/oauth/api_connectors/3/connect', {
        return_to: '/company/projects/7/api_connectors/3/edit',
      });
    });

    it('a viewer sees the status but no Connect or Test button, a writer sees them', () => {
      const status = {
        state: 'not_connected' as const,
        flow: 'authorization_code' as const,
        connectedBy: null,
        connectedAt: null,
        expiresAt: null,
        lastError: null,
      };
      const props = {
        project,
        apiConnector: oauthConnector({ oauthConnection: status }),
        operations: [],
        configItemNames: [],
        oauthRedirectUri: REDIRECT_URI,
      };
      const { unmount } = renderAuthedPage(<ApiConnectorPage />, {
        props: { ...props, projectPermissions: { canExecute: false, canManage: false, canManageCompany: false } },
      });
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });

      expect(within(panel).getByText('Not connected')).toBeInTheDocument();
      expect(within(panel).queryByRole('button', { name: 'Connect' })).not.toBeInTheDocument();
      unmount();

      renderAuthedPage(<ApiConnectorPage />, { props });
      expect(
        within(screen.getByRole('region', { name: 'Sign-in connection' })).getByRole('button', { name: 'Connect' }),
      ).toBeInTheDocument();
    });

    it('announces a copied redirect URI and keeps the Test result in a live region', async () => {
      answerFetch({ [OAUTH_TEST]: { ok: true, expires_at: null } });
      renderOauth(
        oauthConnector({
          authConfig: {
            flow: 'client_credentials',
            token_url: 'https://auth.example.com/token',
            client_id_item: 'BILLING_ID',
            client_secret_item: 'BILLING_SECRET',
          },
        }),
      );
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });
      const live = within(panel).getByRole('status');
      expect(live).toBeEmptyDOMElement();

      await userEvent.click(within(panel).getByRole('button', { name: 'Test' }));

      await waitFor(() => expect(live).toHaveTextContent('Got a token.'));
    });

    it('a connected connection says who connected it and when it expires', () => {
      renderOauth(
        oauthConnector({
          oauthConnection: {
            state: 'connected',
            flow: 'authorization_code',
            connectedBy: { id: 1, name: 'Ada' },
            connectedAt: '2026-01-01T00:00:00Z',
            expiresAt: '2030-01-01T00:00:00Z',
            lastError: null,
          },
        }),
      );
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });

      expect(within(panel).getByText('Connected as Ada')).toBeInTheDocument();
      expect(within(panel).getByText(/^Expires /)).toBeInTheDocument();
      expect(within(panel).getByRole('button', { name: 'Reconnect' })).toBeInTheDocument();
    });

    it('a connection whose refresh failed asks to reconnect and shows the last error', () => {
      renderOauth(
        oauthConnector({
          oauthConnection: {
            state: 'error',
            flow: 'authorization_code',
            connectedBy: { id: 1, name: 'Ada' },
            connectedAt: '2026-01-01T00:00:00Z',
            expiresAt: '2026-01-01T01:00:00Z',
            lastError: 'status=400',
          },
        }),
      );
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });

      expect(within(panel).getByText('Needs reconnecting')).toBeInTheDocument();
      expect(within(panel).getByText('status=400')).toBeInTheDocument();
      expect(within(panel).getByRole('button', { name: 'Reconnect' })).toBeInTheDocument();
    });

    it('client credentials shows Test and its result', async () => {
      answerFetch({ [OAUTH_TEST]: { ok: true, expires_at: '2030-01-01T00:00:00Z' } });
      renderOauth(
        oauthConnector({
          authConfig: {
            flow: 'client_credentials',
            token_url: 'https://auth.example.com/token',
            scopes: [],
            client_id_item: 'BILLING_ID',
            client_secret_item: 'BILLING_SECRET',
          },
          oauthConnection: {
            state: 'not_connected',
            flow: 'client_credentials',
            connectedBy: null,
            connectedAt: null,
            expiresAt: null,
            lastError: null,
          },
        }),
      );
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });

      expect(within(panel).queryByRole('button', { name: 'Connect' })).not.toBeInTheDocument();
      expect(within(panel).queryByText(/Redirect URI/)).not.toBeInTheDocument();
      await userEvent.click(within(panel).getByRole('button', { name: 'Test' }));

      expect(await within(panel).findByText(/^Got a token\. It expires /)).toBeInTheDocument();
    });

    it('a failed Test shows the provider error', async () => {
      answerFetch({ [OAUTH_TEST]: { ok: false, error: 'The provider refused the client.' } });
      renderOauth(
        oauthConnector({
          authConfig: {
            flow: 'client_credentials',
            token_url: 'https://auth.example.com/token',
            client_id_item: 'BILLING_ID',
            client_secret_item: 'BILLING_SECRET',
          },
        }),
      );

      await userEvent.click(screen.getByRole('button', { name: 'Test' }));

      expect(await screen.findByText('The provider refused the client.')).toBeInTheDocument();
    });

    it('an errored connection shows Reconnect and the last error', () => {
      renderOauth(
        oauthConnector({
          oauthConnection: {
            state: 'error',
            flow: 'authorization_code',
            connectedBy: { id: 1, name: 'Ada' },
            connectedAt: '2026-01-01T00:00:00Z',
            expiresAt: null,
            lastError: 'invalid_grant: the refresh token was revoked',
          },
        }),
      );
      const panel = screen.getByRole('region', { name: 'Sign-in connection' });

      expect(within(panel).getByText('Needs reconnecting')).toBeInTheDocument();
      expect(within(panel).getByText('invalid_grant: the refresh token was revoked')).toBeInTheDocument();
      expect(within(panel).getByRole('button', { name: 'Reconnect' })).toBeInTheDocument();
    });

    it('editing an OAuth connector loads its settings and saves them again', async () => {
      renderOauth();

      expect(screen.getByRole('textbox', { name: 'Token URL' })).toHaveValue('https://auth.example.com/token');
      expect(screen.getByRole('textbox', { name: 'Authorization URL' })).toHaveValue(
        'https://auth.example.com/authorize',
      );
      expect(screen.getByRole('combobox', { name: 'Client ID' })).toHaveValue('BILLING_ID');
      expect(screen.getByText(`Register this redirect URI in the provider's app: ${REDIRECT_URI}`)).toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: 'Save changes' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3',
        {
          apiConnector: expect.objectContaining({
            authType: 'oauth2',
            authConfig: {
              flow: 'authorization_code',
              token_url: 'https://auth.example.com/token',
              authorization_url: 'https://auth.example.com/authorize',
              scopes: ['invoices.read', 'invoices.write'],
              client_id_item: 'BILLING_ID',
              client_secret_item: 'BILLING_SECRET',
              token_auth: 'basic',
              scope_separator: ',',
              extra_authorize_params: { access_type: 'offline' },
            },
          }),
        },
        expect.any(Object),
      );
    });

    it('creates an OAuth connector from the fields', async () => {
      renderAuthedPage(<ApiConnectorPage />, {
        props: {
          project,
          apiConnector: null,
          operations: [],
          configItemNames: ['CRM_ID'],
          oauthRedirectUri: REDIRECT_URI,
        },
      });

      await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'crm');
      await userEvent.type(screen.getByRole('textbox', { name: 'Base URL' }), 'https://api.crm.example.com');
      await choose('Authentication', 'OAuth 2.0');
      await userEvent.type(screen.getByRole('textbox', { name: 'Token URL' }), 'https://auth.crm.example.com/token');
      await userEvent.type(
        screen.getByRole('textbox', { name: 'Authorization URL' }),
        'https://auth.crm.example.com/authorize',
      );
      await userEvent.type(screen.getByRole('combobox', { name: 'Scopes' }), 'contacts.read{Enter}');
      await choose('Client ID', 'CRM_ID');
      await userEvent.click(screen.getByRole('button', { name: 'Create connector' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors',
        {
          apiConnector: expect.objectContaining({
            authType: 'oauth2',
            authConfig: expect.objectContaining({
              flow: 'authorization_code',
              token_url: 'https://auth.crm.example.com/token',
              authorization_url: 'https://auth.crm.example.com/authorize',
              scopes: ['contacts.read'],
              client_id_item: 'CRM_ID',
            }),
          }),
        },
        expect.any(Object),
      );
    });
  });

  describe('pagination', () => {
    const edit = (operation: ReturnType<typeof buildApiOperation>) =>
      renderAuthedPage(<ApiConnectorPage />, {
        props: { project, apiConnector: buildApiConnector({ id: 3 }), operations: [operation], configItemNames: [] },
      });

    it('the pagination editor saves a cursor block for a read operation and is hidden for a write', async () => {
      vi.mocked(router.patch).mockClear();
      edit(buildApiOperation());
      await userEvent.click(screen.getByRole('button', { name: 'Edit list_invoices' }));
      const dialog = await screen.findByRole('dialog');

      await choose('Pagination', 'Cursor');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Cursor parameter' }), 'cursor');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Next cursor path' }), 'meta.next');
      await userEvent.type(within(dialog).getByRole('textbox', { name: 'Items path' }), 'data');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Save operation' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3/api_operations/11',
        {
          apiOperation: expect.objectContaining({
            paginationConfig: {
              kind: 'cursor',
              cursor_param: 'cursor',
              next_cursor_path: 'meta.next',
              items_path: 'data',
            },
          }),
        },
        expect.any(Object),
      );
    });

    it('is hidden for a write operation and sends no pagination', async () => {
      vi.mocked(router.patch).mockClear();
      edit(
        buildApiOperation({
          id: 12,
          name: 'create_invoice',
          httpMethod: 'POST',
          effect: 'write',
          minimumEffect: 'write',
        }),
      );
      await userEvent.click(screen.getByRole('button', { name: 'Edit create_invoice' }));
      const dialog = await screen.findByRole('dialog');

      expect(within(dialog).queryByRole('combobox', { name: 'Pagination' })).not.toBeInTheDocument();
      await userEvent.click(within(dialog).getByRole('button', { name: 'Save operation' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3/api_operations/12',
        { apiOperation: expect.objectContaining({ paginationConfig: null }) },
        expect.any(Object),
      );
    });

    it('shows a stored pagination and can turn it off', async () => {
      vi.mocked(router.patch).mockClear();
      edit(buildApiOperation({ paginationConfig: { kind: 'page', page_param: 'page' } }));
      await userEvent.click(screen.getByRole('button', { name: 'Edit list_invoices' }));
      const dialog = await screen.findByRole('dialog');

      expect(within(dialog).getByRole('combobox', { name: 'Pagination' })).toHaveValue('Page number');
      expect(within(dialog).getByRole('textbox', { name: 'Page parameter' })).toHaveValue('page');
      await choose('Pagination', 'None');
      await userEvent.click(within(dialog).getByRole('button', { name: 'Save operation' }));

      expect(router.patch).toHaveBeenCalledWith(
        '/company/projects/7/api_connectors/3/api_operations/11',
        { apiOperation: expect.objectContaining({ paginationConfig: null }) },
        expect.any(Object),
      );
    });
  });
});
