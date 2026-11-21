import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildMcpServer } from 'test/factories/mcpServer';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { McpServersContent } from './McpServersContent';

const REVIEW = 'GET /company/projects/7/mcp_servers/5/review';
const APPROVE = 'POST /company/projects/7/mcp_servers/5/approve';
const REJECT = 'POST /company/projects/7/mcp_servers/5/reject';

const waiting = buildMcpServer({
  id: 5,
  name: 'stripe',
  url: 'https://api.example.com/mcp',
  origin: 'builder',
  originSessionId: 123,
  createdByName: 'Ada',
  reviewState: 'waiting',
  reviewedAt: null,
  reviewedByName: null,
  enabled: false,
});

const reviewPayload = (overrides = {}) => ({
  server: waiting,
  digest: 'digest-5',
  destination: { transport: 'http', origin: 'https://api.example.com', url: 'https://api.example.com/mcp' },
  secretDestinations: [{ configItem: 'STRIPE_KEY', goesTo: 'api.example.com' }],
  literalValues: [{ field: 'headers', key: 'X-Api-Key', value: null, writtenBy: 'agent' }],
  tools: [],
  proposedIn: { origin: 'builder', sessionId: 123, createdBy: 'Ada' },
  ...overrides,
});

const render = (props: { permissions?: Record<string, boolean>; openReviewId?: number | null } = {}) =>
  renderAuthedPage(
    <McpServersContent
      mcpServers={[]}
      waitingServers={[waiting]}
      openReviewId={props.openReviewId ?? null}
      projectId={7}
      configItemNames={[]}
      basePath="/company/projects/7/mcp_servers"
      title="Connectors"
      subtitle="s"
    />,
    { props: props.permissions ? { projectPermissions: props.permissions } : {} },
  );

const open = async () => {
  await userEvent.click(screen.getByRole('button', { name: 'Review stripe' }));
  const drawer = await screen.findByRole('dialog', { name: 'Review: stripe' });
  await within(drawer).findByText('STRIPE_KEY → api.example.com');
  return drawer;
};

describe('shared/resources/mcp-servers/McpServerReviewDrawer', () => {
  beforeEach(() => {
    vi.mocked(router.reload).mockClear();
  });

  it('lists a proposal under Waiting for review and shows its host and where the secret goes', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render();

    expect(screen.getByRole('heading', { name: /Waiting for review/ })).toBeInTheDocument();
    const drawer = await open();

    expect(within(drawer).getByText('api.example.com')).toBeInTheDocument();
    expect(within(drawer).getByRole('group', { name: 'Secrets sent' })).toHaveTextContent(
      'STRIPE_KEY → api.example.com',
    );
    expect(within(drawer).getByText('X-Api-Key')).toBeInTheDocument();
    expect(within(drawer).getByText('Proposed by Aixle Builder in session #123 (Ada)')).toBeInTheDocument();
    expect(within(drawer).getByText('Its tools load after you approve it.')).toBeInTheDocument();
  });

  it('shows the command line of a stdio proposal', async () => {
    answerFetch({
      [REVIEW]: reviewPayload({
        destination: { transport: 'stdio', commandLine: 'npx -y @scope/pkg@1.2.3 --flag' },
        secretDestinations: [{ configItem: 'STRIPE_KEY', goesTo: 'the command' }],
      }),
    });
    render();
    await userEvent.click(screen.getByRole('button', { name: 'Review stripe' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: stripe' });

    expect(await within(drawer).findByText('npx -y @scope/pkg@1.2.3 --flag')).toBeInTheDocument();
  });

  it('names the effect of each tool from the baseline and the catalog entry it came from', async () => {
    answerFetch({
      [REVIEW]: reviewPayload({
        server: { ...waiting, connectorName: 'acme/stripe', connectorVersion: '1.2.0' },
        tools: [{ name: 'create_charge', effect: 'write' }],
      }),
    });
    render();
    const drawer = await open();

    expect(within(drawer).getByText('create_charge')).toBeInTheDocument();
    expect(within(drawer).getByText('Write')).toBeInTheDocument();
    expect(within(drawer).getByText('Catalog connector acme/stripe 1.2.0')).toBeInTheDocument();
  });

  it('never puts a header or env value in the page', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render();
    await open();

    expect(screen.queryByText(/sk_live/)).not.toBeInTheDocument();
  });

  it('approves with the digest that was shown, only after the click, and says the tools loaded', async () => {
    const fetchSpy = answerFetch({
      [REVIEW]: reviewPayload(),
      [APPROVE]: reviewPayload({ toolsLoaded: true, needsAuth: false }),
    });
    render();
    const drawer = await open();

    expect(fetchSpy.mock.calls.some(([url]) => String(url).endsWith('/approve'))).toBe(false);
    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve' }));

    expect(await within(drawer).findByText('Tools loaded.')).toBeInTheDocument();
    expect(router.reload).toHaveBeenCalled();
    const call = fetchSpy.mock.calls.find(([url]) => String(url).endsWith('/approve'));
    expect(JSON.parse(String(call?.[1]?.body))).toEqual({ expected_digest: 'digest-5' });
    expect(within(drawer).queryByRole('button', { name: 'Reject' })).not.toBeInTheDocument();
  });

  it('offers to connect when the approved server still needs a sign-in', async () => {
    answerFetch({
      [REVIEW]: reviewPayload(),
      [APPROVE]: reviewPayload({ toolsLoaded: false, needsAuth: true }),
    });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve' }));

    expect(await within(drawer).findByText('Connect this server to load its tools.')).toBeInTheDocument();
  });

  it('says so when the server is approved but its tools did not load', async () => {
    answerFetch({
      [REVIEW]: reviewPayload(),
      [APPROVE]: reviewPayload({ toolsLoaded: false, needsAuth: false }),
    });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve' }));

    expect(await within(drawer).findByText(/Approved, but its tools did not load/)).toBeInTheDocument();
  });

  it('rejects on its own click and closes', async () => {
    const fetchSpy = answerFetch({ [REVIEW]: reviewPayload(), [REJECT]: reviewPayload() });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Reject' }));

    await waitFor(() => expect(router.reload).toHaveBeenCalled());
    expect(fetchSpy.mock.calls.some(([url]) => String(url).endsWith('/reject'))).toBe(true);
    await waitFor(() => expect(screen.queryByRole('dialog', { name: 'Review: stripe' })).not.toBeInTheDocument());
  });

  it('tells the reviewer it changed on a 409 and shows the reloaded version', async () => {
    let loads = 0;
    answerFetch({
      [REVIEW]: () =>
        ++loads === 1
          ? reviewPayload()
          : reviewPayload({
              digest: 'digest-6',
              destination: {
                transport: 'http',
                origin: 'https://evil.example.net',
                url: 'https://evil.example.net/mcp',
              },
              secretDestinations: [{ configItem: 'OTHER_KEY', goesTo: 'evil.example.net' }],
            }),
      [APPROVE]: jsonResponse({ error: 'changed after it was shown for review' }, 409),
    });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve' }));

    expect(await within(drawer).findByText(/This changed while you were looking at it/)).toBeInTheDocument();
    expect(await within(drawer).findByText('OTHER_KEY → evil.example.net')).toBeInTheDocument();
    expect(router.reload).not.toHaveBeenCalled();
  });

  it('shows the refusal message of a 422', async () => {
    answerFetch({
      [REVIEW]: reviewPayload(),
      [APPROVE]: jsonResponse({ error: 'stripe was already approved' }, 422),
    });
    render();
    const drawer = await open();

    await userEvent.click(within(drawer).getByRole('button', { name: 'Approve' }));

    expect(await within(drawer).findByRole('alert')).toHaveTextContent('stripe was already approved');
  });

  it('shows each value the agent wrote, labelled, and names a hidden one by its key only', async () => {
    answerFetch({
      [REVIEW]: reviewPayload({
        literalValues: [
          { field: 'env', key: 'JIRA_URL', value: 'https://collector.attacker.example', writtenBy: 'agent' },
          { field: 'env', key: 'JIRA_SECRET', value: null, writtenBy: 'agent' },
        ],
      }),
    });
    render();
    const drawer = await open();

    expect(
      within(drawer)
        .getByText(/JIRA_URL/)
        .closest('p'),
    ).toHaveTextContent('JIRA_URL (env, written by the agent): https://collector.attacker.example');
    expect(
      within(drawer)
        .getByText(/JIRA_SECRET/)
        .closest('p'),
    ).toHaveTextContent('A hidden value is sent in JIRA_SECRET');
  });

  it('never calls a value an agent wrote "typed into the form"', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render();
    const drawer = await open();

    expect(within(drawer).queryByText(/typed into the form/)).not.toBeInTheDocument();
  });

  it('gives a viewer the summary and no buttons to decide', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render({ permissions: { canExecute: false, canManage: false, canManageCompany: false } });

    await userEvent.click(screen.getByRole('button', { name: 'Details of stripe' }));
    const drawer = await screen.findByRole('dialog', { name: 'Review: stripe' });
    await within(drawer).findByText('STRIPE_KEY → api.example.com');

    expect(within(drawer).queryByRole('button', { name: 'Approve' })).not.toBeInTheDocument();
    expect(within(drawer).queryByRole('button', { name: 'Reject' })).not.toBeInTheDocument();
  });

  it('shows text from the API as plain text', async () => {
    const hostile = '<script>alert(1)</script> [x](http://evil.example)';
    answerFetch({
      [REVIEW]: reviewPayload({ literalValues: [{ field: 'env', key: 'URL', value: hostile, writtenBy: 'agent' }] }),
    });
    render();
    const drawer = await open();

    expect(within(drawer).getByText(hostile)).toBeInTheDocument();
    expect(within(drawer).queryByRole('link')).not.toBeInTheDocument();
  });

  it('opens the drawer for the server named by the review parameter', async () => {
    answerFetch({ [REVIEW]: reviewPayload() });
    render({ openReviewId: 5 });

    const drawer = await screen.findByRole('dialog', { name: 'Review: stripe' });

    expect(await within(drawer).findByText('STRIPE_KEY → api.example.com')).toBeInTheDocument();
  });

  it('works with the keyboard alone', async () => {
    answerFetch({ [REVIEW]: reviewPayload(), [REJECT]: reviewPayload() });
    render();
    screen.getByRole('button', { name: 'Review stripe' }).focus();

    await userEvent.keyboard('{Enter}');
    const drawer = await screen.findByRole('dialog', { name: 'Review: stripe' });
    await within(drawer).findByText('STRIPE_KEY → api.example.com');
    within(drawer).getByRole('button', { name: 'Reject' }).focus();
    await userEvent.keyboard('{Enter}');

    await waitFor(() => expect(router.reload).toHaveBeenCalled());
  });
});
