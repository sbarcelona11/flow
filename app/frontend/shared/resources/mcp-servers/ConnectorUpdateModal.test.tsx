import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildMcpServer } from 'test/factories/mcpServer';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import { McpServersContent } from './McpServersContent';

const PREVIEW = 'GET /company/projects/7/mcp_servers/5/connector_update';
const APPLY = 'POST /company/projects/7/mcp_servers/5/update_connector';

const installed = buildMcpServer({
  id: 5,
  name: 'acme',
  transport: 'stdio',
  url: null,
  command: 'npx @acme/mcp@1.0.0',
  connectorName: 'io.github.acme/mcp',
  connectorVersion: '1.0.0',
  connectorUpdateVersion: '2.0.0',
  reviewState: 'reviewed',
});

const plan = (overrides = {}) => ({
  fromVersion: '1.0.0',
  toVersion: '2.0.0',
  blocked: false,
  blockedReason: null,
  from: { transport: 'stdio', commandLine: 'npx @acme/mcp@1.0.0' },
  to: { transport: 'stdio', commandLine: 'npx @acme/mcp@2.0.0' },
  destinationChanged: true,
  secrets: [{ id: 'env.ACME_TOKEN', field: 'env', key: 'ACME_TOKEN', configItems: ['ACME'] }],
  requiredInputs: [],
  digest: 'plan-1',
  ...overrides,
});

const render = () =>
  renderAuthedPage(
    <McpServersContent
      mcpServers={[installed]}
      waitingServers={[]}
      openReviewId={null}
      projectId={7}
      configItemNames={[]}
      basePath="/company/projects/7/mcp_servers"
      title="Connectors"
      subtitle="s"
    />,
  );

const open = async () => {
  await userEvent.click(screen.getByRole('button', { name: /Update available/ }));
  const modal = await screen.findByRole('dialog', { name: 'Update acme' });
  await within(modal).findByRole('group', { name: 'Destination change' });
  return modal;
};

const sentBody = (spy: ReturnType<typeof answerFetch>) => {
  const call = spy.mock.calls.find(([url]) => String(url).endsWith('/update_connector'));
  return JSON.parse(String(call?.[1]?.body)) as unknown;
};

describe('shared/resources/mcp-servers/ConnectorUpdateModal', () => {
  beforeEach(() => {
    vi.mocked(router.reload).mockClear();
  });

  it('shows where the new version runs and asks before a stored value goes there', async () => {
    answerFetch({ [PREVIEW]: plan() });
    render();
    const modal = await open();

    const change = within(modal).getByRole('group', { name: 'Destination change' });
    expect(within(change).getByText('Destination changes from')).toBeInTheDocument();
    expect(within(change).getByText('npx @acme/mcp@1.0.0')).toBeInTheDocument();
    expect(within(change).getByText('npx @acme/mcp@2.0.0')).toBeInTheDocument();
    expect(
      within(modal).getByRole('checkbox', { name: 'Send ACME_TOKEN (Config Item ACME) to npx @acme/mcp@2.0.0' }),
    ).not.toBeChecked();
  });

  it('applies the plan it showed, with only the values the person ticked', async () => {
    const spy = answerFetch({
      [PREVIEW]: plan(),
      [APPLY]: { name: 'acme', version: '2.0.0', droppedSecrets: [] },
    });
    render();
    const modal = await open();

    await userEvent.click(within(modal).getByRole('checkbox', { name: /Send ACME_TOKEN/ }));
    await userEvent.click(within(modal).getByRole('button', { name: 'Update' }));

    expect(await screen.findByText('acme updated to 2.0.0.')).toBeInTheDocument();
    expect(sentBody(spy)).toEqual({ expected_digest: 'plan-1', confirmed_secrets: ['env.ACME_TOKEN'] });
    expect(router.reload).toHaveBeenCalled();
  });

  it('shows the new plan instead of applying when the registry changed it', async () => {
    let previews = 0;
    answerFetch({
      [PREVIEW]: () => {
        previews += 1;
        return plan(
          previews > 1 ? { to: { transport: 'stdio', commandLine: 'uvx acme-mcp==2.0.0' }, digest: 'plan-2' } : {},
        );
      },
      [APPLY]: jsonResponse({ error: 'changed' }, 409),
    });
    render();
    const modal = await open();

    await userEvent.click(within(modal).getByRole('checkbox', { name: /Send ACME_TOKEN/ }));
    await userEvent.click(within(modal).getByRole('button', { name: 'Update' }));

    expect(await within(modal).findByText(/changed this update while you were looking at it/)).toBeInTheDocument();
    expect(await within(modal).findByRole('checkbox', { name: /to uvx acme-mcp==2.0.0/ })).not.toBeChecked();
    expect(router.reload).not.toHaveBeenCalled();
  });

  it('offers no update when the version no longer has the install option in use', async () => {
    answerFetch({
      [PREVIEW]: plan({
        blocked: true,
        blockedReason: 'This version no longer offers the install option you are using',
        to: null,
        secrets: [],
        digest: null,
      }),
    });
    render();
    await userEvent.click(screen.getByRole('button', { name: /Update available/ }));
    const modal = await screen.findByRole('dialog', { name: 'Update acme' });

    expect(await within(modal).findByText(/no longer offers the install option/)).toBeInTheDocument();
    expect(within(modal).getByRole('button', { name: 'Update' })).toBeDisabled();
  });
});
