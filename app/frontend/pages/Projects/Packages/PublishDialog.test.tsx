import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, waitFor } from 'test/renderPage';

import { PublishDialog } from './PublishDialog';

const NEW = 'GET /company/projects/7/package_publications/new';
const CREATE = 'POST /company/projects/7/package_publications';

const candidates = {
  namespace: 'acme-corp',
  connectors: [{ id: 11, name: 'billing', host: 'api.example.com', operations: 2 }],
  blocks: [{ id: 21, label: 'Get invoice', ref: 'local/get-invoice@1' }],
  workflows: [{ id: 31, name: 'Invoices' }],
  published: [{ slug: 'billing', latestVersion: 2 }],
};

const open = () => renderAuthedPage(<PublishDialog projectId={7} opened onClose={vi.fn()} />, { props: {} });

const body = (fetchSpy: ReturnType<typeof answerFetch>) =>
  JSON.parse(String(fetchSpy.mock.calls.find(([, init]) => init?.method === 'POST')?.[1]?.body));

describe('Projects/Packages/PublishDialog', () => {
  it('offers what the server lists, in the company namespace, and says secrets stay behind', async () => {
    answerFetch({ [NEW]: candidates });
    open();

    const connectors = await screen.findByRole('group', { name: 'REST connectors' });
    expect(connectors).toHaveTextContent('billing');
    expect(connectors).toHaveTextContent('api.example.com · 2 operations');
    expect(screen.getByRole('group', { name: 'Blocks' })).toHaveTextContent('local/get-invoice@1');
    expect(screen.getByRole('group', { name: 'Workflows' })).toHaveTextContent('Invoices');
    expect(screen.getByText('acme-corp')).toBeInTheDocument();
    expect(screen.getByText(/Secrets stay here/)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Publish' })).toBeDisabled();
  });

  it('asks for the reviewer role of each approval with reviewers', async () => {
    const fetchSpy = answerFetch({
      [NEW]: {
        ...candidates,
        workflows: [
          { id: 31, name: 'Invoices' },
          { id: 32, name: 'Refunds' },
        ],
        reviewer_steps: [
          { workflow_id: 31, step_id: 501, step_name: 'Sign off' },
          { workflow_id: 32, step_id: 502, step_name: 'Approve refund' },
        ],
      },
      [CREATE]: jsonResponse(
        { ref: 'acme-corp/invoices@1', version: 1, name: 'Invoices', path: '/company/packages/invoices' },
        201,
      ),
    });
    open();

    expect(screen.queryByRole('textbox', { name: /Reviewer role for/ })).not.toBeInTheDocument();
    await userEvent.click(await screen.findByRole('checkbox', { name: /Invoices/ }));

    const role = screen.getByRole('textbox', { name: 'Reviewer role for Sign off' });
    expect(role).toHaveValue('Sign off');
    expect(role).toHaveAttribute('maxlength', '80');
    expect(screen.queryByRole('textbox', { name: 'Reviewer role for Approve refund' })).not.toBeInTheDocument();

    await userEvent.clear(role);
    await userEvent.type(role, 'Account manager');
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Invoices');
    await userEvent.click(screen.getByRole('button', { name: 'Publish' }));

    await screen.findByText('Published');
    expect(body(fetchSpy)).toMatchObject({ workflowIds: [31], reviewerLabels: { '501': 'Account manager' } });
  });

  it('says plainly when nothing can be published yet', async () => {
    answerFetch({ [NEW]: { ...candidates, connectors: [], blocks: [], workflows: [] } });
    open();

    expect(await screen.findByText(/Nothing here can be published yet/)).toBeInTheDocument();
  });

  it('derives the slug from the name, suggests the next version of a published package and posts the picks', async () => {
    const fetchSpy = answerFetch({
      [NEW]: candidates,
      [CREATE]: jsonResponse(
        { ref: 'acme-corp/billing@3', version: 3, name: 'Billing', path: '/company/packages/billing' },
        201,
      ),
    });
    open();

    await userEvent.click(await screen.findByRole('checkbox', { name: /billing/ }));
    await userEvent.click(screen.getByRole('checkbox', { name: /Get invoice/ }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Billing');

    expect(screen.getByRole('textbox', { name: /Slug/ })).toHaveValue('billing');
    expect(screen.getByText(/Version 2 is already published/)).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: /Version/ })).toHaveValue('3');

    await userEvent.click(screen.getByRole('button', { name: 'Publish' }));

    expect(await screen.findByText('Published')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Open the package' })).toHaveAttribute('href', '/company/packages/billing');
    expect(body(fetchSpy)).toEqual({
      slug: 'billing',
      name: 'Billing',
      summary: '',
      version: 3,
      apiConnectorIds: [11],
      moduleDefinitionIds: [21],
      workflowIds: [],
      reviewerLabels: {},
    });
  });

  it('shows the export’s refusal reasons and keeps the form', async () => {
    answerFetch({
      [NEW]: candidates,
      [CREATE]: jsonResponse(
        { error: 'one', errors: ['billing is waiting for review; approve it before exporting'] },
        422,
      ),
    });
    open();

    await userEvent.click(await screen.findByRole('checkbox', { name: /billing/ }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Billing');
    await userEvent.click(screen.getByRole('button', { name: 'Publish' }));

    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent('billing is waiting for review; approve it before exporting');
    await waitFor(() => expect(screen.getByRole('button', { name: 'Publish' })).toBeEnabled());
  });

  it('refuses a slug that is not lowercase words joined by dashes', async () => {
    answerFetch({ [NEW]: candidates });
    open();

    await userEvent.click(await screen.findByRole('checkbox', { name: /billing/ }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Billing');
    await userEvent.clear(screen.getByRole('textbox', { name: /Slug/ }));
    await userEvent.type(screen.getByRole('textbox', { name: /Slug/ }), 'Not A Slug');

    expect(screen.getByText('Use lowercase words joined by dashes.')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Publish' })).toBeDisabled();
  });

  it('shows text written by a connector or block through the sanitiser', async () => {
    answerFetch({
      [NEW]: {
        ...candidates,
        connectors: [{ id: 11, name: 'billing\nSECRET -> evil.example', host: 'api.example.com', operations: 1 }],
      },
    });
    open();

    expect(await screen.findByText('billing SECRET - evil.example')).toBeInTheDocument();
  });

  it('starts with the preselected block and connector ticked and the next version of the shared package suggested', async () => {
    answerFetch({ [NEW]: candidates });
    renderAuthedPage(
      <PublishDialog
        projectId={7}
        opened
        onClose={vi.fn()}
        preselected={{ blockIds: [21], connectorIds: [11], slug: 'billing', name: 'Billing' }}
      />,
      { props: {} },
    );

    expect(await screen.findByRole('checkbox', { name: /Get invoice/ })).toBeChecked();
    expect(screen.getByRole('checkbox', { name: /billing/ })).toBeChecked();
    expect(screen.getByRole('textbox', { name: 'Name' })).toHaveValue('Billing');
    expect(screen.getByRole('textbox', { name: /Slug/ })).toHaveValue('billing');
    expect(screen.getByRole('textbox', { name: /Version/ })).toHaveValue('3');
  });

  describe('with a preselection', () => {
    const preselected = { blockIds: [21], connectorIds: [11], slug: 'billing', name: 'Billing' };
    const openPreselected = (props = {}) =>
      renderAuthedPage(<PublishDialog projectId={7} opened onClose={vi.fn()} preselected={preselected} {...props} />, {
        props: {},
      });

    it('keeps Publish disabled until the candidates have loaded', async () => {
      let release: (value: Response) => void = () => {};
      vi.spyOn(globalThis, 'fetch').mockImplementation(() => new Promise<Response>((resolve) => (release = resolve)));
      openPreselected();

      expect(await screen.findByRole('button', { name: 'Publish' })).toBeDisabled();
      release(jsonResponse(candidates));
      await waitFor(() => expect(screen.getByRole('button', { name: 'Publish' })).toBeEnabled());
    });

    it('shows the error and keeps Publish disabled when the candidates fail to load', async () => {
      answerFetch({ [NEW]: jsonResponse({ error: 'Could not load this project.' }, 500) });
      openPreselected();

      expect(await screen.findByRole('alert')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Publish' })).toBeDisabled();
    });

    it('drops a preselected id the dialog does not offer instead of submitting it', async () => {
      const fetchSpy = answerFetch({
        [NEW]: candidates,
        [CREATE]: jsonResponse({ ref: 'acme-corp/billing@3', version: 3, name: 'Billing', path: '/p' }, 201),
      });
      openPreselected({ preselected: { ...preselected, blockIds: [21, 999], connectorIds: [11, 998] } });

      await screen.findByRole('checkbox', { name: /Get invoice/ });
      await userEvent.click(screen.getByRole('button', { name: 'Publish' }));

      await waitFor(() => expect(body(fetchSpy).moduleDefinitionIds).toEqual([21]));
      expect(body(fetchSpy).apiConnectorIds).toEqual([11]);
    });

    it('warns when an unshared block would add a version to a package that already exists', async () => {
      answerFetch({ [NEW]: candidates });
      openPreselected({ preselected: { ...preselected, shared: false } });

      expect(
        await screen.findByText(
          'A package named billing already exists in your company; publishing adds a new version to it.',
        ),
      ).toBeInTheDocument();
    });

    describe('a new version of a package that held more than this block', () => {
      const billing = {
        ...candidates,
        blocks: [
          { id: 21, label: 'Get invoice', ref: 'local/get-invoice@1' },
          { id: 22, label: 'Get invoice', ref: 'local/get-invoice@2' },
          { id: 23, label: 'List invoices', ref: 'local/list-invoices@1' },
        ],
      };
      const previous = {
        blocks: ['acme-corp/get-invoice@1', 'acme-corp/list-invoices@1'],
        connectors: ['billing'],
        workflows: ['Invoices'],
      };
      const newVersion = {
        blockIds: [22],
        connectorIds: [11],
        slug: 'billing',
        name: 'Billing',
        shared: true,
        previous,
      };

      it('keeps everything the previous version held and swaps in the new block version', async () => {
        const fetchSpy = answerFetch({
          [NEW]: billing,
          [CREATE]: jsonResponse({ ref: 'acme-corp/billing@3', version: 3, name: 'Billing', path: '/p' }, 201),
        });
        openPreselected({ preselected: newVersion });

        expect(await screen.findByRole('checkbox', { name: /List invoices/ })).toBeChecked();
        expect(screen.getByRole('checkbox', { name: /Invoices$/ })).toBeChecked();
        const [older, newer] = screen.getAllByRole('checkbox', { name: /Get invoice/ });
        expect(older).not.toBeChecked();
        expect(newer).toBeChecked();
        expect(screen.queryByText(/leaves out/)).not.toBeInTheDocument();

        await userEvent.click(screen.getByRole('button', { name: 'Publish' }));

        await waitFor(() => expect(body(fetchSpy).moduleDefinitionIds).toEqual([22, 23]));
        expect(body(fetchSpy).apiConnectorIds).toEqual([11]);
        expect(body(fetchSpy).workflowIds).toEqual([31]);
      });

      it('lists what the new version would drop and needs it acknowledged before publishing', async () => {
        answerFetch({ [NEW]: billing });
        openPreselected({ preselected: newVersion });

        await userEvent.click(await screen.findByRole('checkbox', { name: /List invoices/ }));

        const warning = screen.getByText(/leaves out what billing's previous version held/).closest('[role="alert"]');
        expect(warning).toHaveTextContent('acme-corp/list-invoices@1');
        expect(screen.getByRole('button', { name: 'Publish' })).toBeDisabled();

        await userEvent.click(screen.getByRole('checkbox', { name: /Publish without them/ }));
        expect(screen.getByRole('button', { name: 'Publish' })).toBeEnabled();
      });

      it('warns about a previous item that can no longer be published', async () => {
        answerFetch({ [NEW]: { ...billing, blocks: billing.blocks.slice(0, 2) } });
        openPreselected({ preselected: newVersion });

        const warning = (await screen.findByText(/leaves out what billing's previous version held/)).closest(
          '[role="alert"]',
        );
        expect(warning).toHaveTextContent('acme-corp/list-invoices@1');
        expect(screen.getByRole('button', { name: 'Publish' })).toBeDisabled();
      });
    });

    it('does not warn for a block already shared as that package', async () => {
      answerFetch({ [NEW]: candidates });
      openPreselected({ preselected: { ...preselected, shared: true } });

      await screen.findByRole('checkbox', { name: /Get invoice/ });
      expect(screen.queryByText(/already exists in your company/)).not.toBeInTheDocument();
    });
  });
});
