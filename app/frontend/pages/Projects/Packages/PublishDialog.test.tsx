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

    it('does not warn for a block already shared as that package', async () => {
      answerFetch({ [NEW]: candidates });
      openPreselected({ preselected: { ...preselected, shared: true } });

      await screen.findByRole('checkbox', { name: /Get invoice/ });
      expect(screen.queryByText(/already exists in your company/)).not.toBeInTheDocument();
    });
  });
});
