import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import type { ModuleBlock } from '@/types/generated';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock } from 'test/factories/moduleBlock';
import { buildPackagePermissions, buildTemplateDetail } from 'test/factories/template';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { act, renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import { companyTemplateInstallsPath, newCompanyTemplateInstallPath } from 'shared/routes';

import { InstallBlockDialog } from './InstallBlockDialog';

const entry = buildCompanyBlock({
  key: 'acme/lookup@1',
  label: 'Lookup',
  package: { ref: 'acme/crm@1', namespace: 'acme', slug: 'crm', version: 1, name: 'Crm' },
});

const planBody = (plan: Record<string, unknown> = {}, template: Record<string, unknown> = {}) => ({
  template: buildTemplateDetail({
    namespace: 'acme',
    slug: 'crm',
    version: 1,
    name: 'Crm',
    kind: 'module',
    source: 'company',
    inputs: [],
    requires: { integrations: [], repositories: [], secrets: [] },
    ...template,
  }),
  idempotencyKey: 'key-1',
  companyName: 'Acme',
  projects: [],
  configItems: [],
  selection: { projectId: 7, projectName: null, inputs: [], resolutions: [], secretBindings: [] },
  error: null,
  plan: {
    target: 'existing_project',
    projectName: 'Orders',
    digest: 'digest-1',
    resolved: true,
    items: [{ section: 'modules', key: 'lookup', name: 'Lookup', action: 'create' }],
    boardAction: 'none',
    warnings: [],
    errors: [],
    checklist: [{ kind: 'secret', ref: 'ACME_TOKEN' }],
    permissions: buildPackagePermissions({ secrets: [] }),
    dependencies: [],
    servers: [],
    ...plan,
  },
});

const PLAN = newCompanyTemplateInstallPath();
const INSTALL = `POST ${companyTemplateInstallsPath()}`;

function setup(routes: Record<string, unknown>, reload: () => Promise<ModuleBlock[]> = async () => []) {
  const spy = answerFetch({ [PLAN]: planBody(), ...routes });
  const reloadBlocks = vi.fn(reload);
  const onInsert = vi.fn();
  const onClose = vi.fn();
  renderPage(
    <InstallBlockDialog
      projectId={7}
      entry={entry}
      reloadBlocks={reloadBlocks}
      onInsert={onInsert}
      onClose={onClose}
    />,
  );
  return { spy, reloadBlocks, onInsert, onClose };
}

const posts = (spy: ReturnType<typeof answerFetch>) => spy.mock.calls.filter(([, init]) => init?.method === 'POST');

describe('Projects/Workflows/InstallBlockDialog', () => {
  it('shows the plan and installs only after the person confirms', async () => {
    const block = buildBlock({ key: entry.key, available: true });
    const { spy, reloadBlocks, onInsert } = setup(
      { [INSTALL]: { installId: 5, setupPath: '/company/acme/projects/7/template_installs/5', pendingItems: 0 } },
      async () => [block],
    );

    expect(await screen.findByText('acme/crm@1')).toBeInTheDocument();
    expect(screen.getByText('Lookup')).toBeInTheDocument();
    expect(posts(spy)).toHaveLength(0);
    expect(onInsert).not.toHaveBeenCalled();

    await userEvent.click(screen.getByRole('button', { name: 'Install and add' }));

    await waitFor(() => expect(onInsert).toHaveBeenCalledWith(block));
    expect(posts(spy)).toHaveLength(1);
    const sent = JSON.parse(String(posts(spy)[0][1]?.body));
    expect(sent).toMatchObject({
      namespace: 'acme',
      slug: 'crm',
      version: 1,
      source: 'company',
      project_id: 7,
      digest: 'digest-1',
      idempotency_key: 'key-1',
      enable_now: true,
    });
    expect(reloadBlocks).toHaveBeenCalledTimes(1);
  });

  it('inserts nothing and links to finish the setup when the checklist is not complete', async () => {
    const { reloadBlocks, onInsert } = setup({
      [INSTALL]: { installId: 5, setupPath: '/company/acme/projects/1/template_installs/5', pendingItems: 1 },
    });

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    expect(await screen.findByText('Installed. Finish the setup before adding it.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Finish the setup' })).toHaveAttribute(
      'href',
      '/company/acme/projects/1/template_installs/5',
    );
    expect(onInsert).not.toHaveBeenCalled();
    expect(reloadBlocks).not.toHaveBeenCalled();
    expect(screen.queryByRole('button', { name: 'Install and add' })).not.toBeInTheDocument();
  });

  it('inserts nothing when the install fails', async () => {
    const { onInsert, reloadBlocks } = setup({
      [INSTALL]: jsonResponse({ error: 'Install failed: Name has already been taken' }, 422),
    });

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    expect(await screen.findByText('Install failed: Name has already been taken')).toBeInTheDocument();
    expect(onInsert).not.toHaveBeenCalled();
    expect(reloadBlocks).not.toHaveBeenCalled();
  });

  it('sends the digest of the plan the person last saw', async () => {
    const changed = { ...planBody({ digest: 'digest-2' }), idempotencyKey: 'key-2', error: 'The plan changed' };
    let calls = 0;
    const { spy } = setup({
      [INSTALL]: () =>
        ++calls === 1 ? jsonResponse(changed, 409) : { installId: 6, setupPath: '/x', pendingItems: 1 },
    });

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));
    await screen.findByText('The plan changed');
    await userEvent.click(screen.getByRole('button', { name: 'Install and add' }));
    await screen.findByText('Installed. Finish the setup before adding it.');

    const [, second] = posts(spy).map(([, init]) => JSON.parse(String(init?.body)));
    expect(second).toMatchObject({ digest: 'digest-2', idempotency_key: 'key-2' });
  });

  it("sends to the install page when the plan needs answers the dialog can't take", async () => {
    setup({ [PLAN]: planBody({ resolved: false }) });

    const link = await screen.findByRole('link', { name: 'Open the install page' });
    expect(link.getAttribute('href')).toContain('/template_installs/new?');
    expect(link.getAttribute('href')).toContain('project_id=7');
    expect(link.getAttribute('href')).toContain('source=company');
    expect(screen.queryByRole('button', { name: 'Install and add' })).not.toBeInTheDocument();
  });

  it.each([
    ['errors', { errors: ['Not installable'] }, {}],
    ['required settings', {}, { inputs: [{ key: 'region', label: 'Region', type: 'string', required: true }] }],
    [
      'a secret asked at install',
      {},
      { requires: { integrations: [], repositories: [], secrets: [{ name: 'API_KEY', promptAtInstall: true }] } },
    ],
  ])('offers the install page, not an install, for a plan with %s', async (_name, plan, template) => {
    setup({ [PLAN]: planBody(plan, template) });

    expect(await screen.findByRole('link', { name: 'Open the install page' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install and add' })).not.toBeInTheDocument();
  });

  it('inserts nothing when the installed block is not enabled', async () => {
    const { onInsert, reloadBlocks } = setup(
      { [INSTALL]: { installId: 5, setupPath: '/company/acme/projects/7/template_installs/5', pendingItems: 0 } },
      async () => [buildBlock({ key: entry.key, available: false })],
    );

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    expect(
      await screen.findByText(
        'Installed, but Lookup is switched off or not usable in this project yet, so it was not added.',
      ),
    ).toBeInTheDocument();
    expect(screen.queryByText(/Finish the setup/)).not.toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'See what was installed' })).toBeInTheDocument();
    expect(reloadBlocks).toHaveBeenCalledTimes(1);
    expect(onInsert).not.toHaveBeenCalled();
  });

  it('says so when the install left nothing pending but the block is not in the list under its name', async () => {
    const { onInsert } = setup(
      { [INSTALL]: { installId: 5, setupPath: '/company/acme/projects/7/template_installs/5', pendingItems: 0 } },
      async () => [buildBlock({ key: 'acme/lookup-2@1', available: true })],
    );

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    expect(
      await screen.findByText(
        "Installed, but this project's blocks have no acme/lookup@1, so nothing was added. If it was installed as a copy, add the copy from the Blocks panel.",
      ),
    ).toBeInTheDocument();
    expect(screen.queryByText(/Finish the setup/)).not.toBeInTheDocument();
    expect(onInsert).not.toHaveBeenCalled();
  });

  it('asks to connect an OAuth connector the install made before adding the block', async () => {
    const { onInsert, reloadBlocks } = setup({
      [INSTALL]: {
        installId: 5,
        setupPath: '/company/acme/projects/7/template_installs/5',
        pendingItems: 1,
        connect: [{ name: 'Crm API', path: '/company/acme/projects/7/api_connectors/3/edit' }],
      },
    });

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    expect(await screen.findByText('Installed. Connect Crm API before adding the block.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Connect it first' })).toHaveAttribute(
      'href',
      '/company/acme/projects/7/api_connectors/3/edit',
    );
    expect(onInsert).not.toHaveBeenCalled();
    expect(reloadBlocks).not.toHaveBeenCalled();
  });

  it('shows the server reason and offers no install when the plan cannot be made', async () => {
    setup({ [PLAN]: { ...planBody(), plan: null, error: 'This block was published from this project.' } });

    expect(await screen.findByText('This block was published from this project.')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install and add' })).not.toBeInTheDocument();
  });

  it('plans again, without installing, when a secret choice changes', async () => {
    const withSecret = planBody({ permissions: buildPackagePermissions() });
    const { spy } = setup({ [PLAN]: withSecret, [INSTALL]: { installId: 5, setupPath: '/x', pendingItems: 1 } });
    const enter = await screen.findByRole('radio', { name: 'Enter a value' });
    const before = spy.mock.calls.length;

    await userEvent.click(enter);

    await waitFor(() => expect(spy.mock.calls.length).toBeGreaterThan(before));
    expect(posts(spy)).toHaveLength(0);
    expect(String(spy.mock.calls.at(-1)?.[0])).toContain('secret_bindings');
  });

  it('says the block list could not be reloaded, not that the setup is unfinished, and lets the person leave', async () => {
    const { onInsert, onClose } = setup(
      { [INSTALL]: { installId: 5, setupPath: '/company/acme/projects/7/template_installs/5', pendingItems: 0 } },
      async () => {
        throw new Error('down');
      },
    );

    await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));

    expect(await screen.findByText(/block list could not be reloaded/)).toBeInTheDocument();
    expect(screen.queryByText('Installed. Finish the setup before adding it.')).not.toBeInTheDocument();
    expect(onInsert).not.toHaveBeenCalled();
    await userEvent.click(screen.getByRole('button', { name: 'Close' }));
    expect(onClose).toHaveBeenCalled();
  });

  it('recovers when the block list never answers', async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    try {
      const { onInsert } = setup(
        { [INSTALL]: { installId: 5, setupPath: '/company/acme/projects/7/template_installs/5', pendingItems: 0 } },
        () => new Promise<ModuleBlock[]>(() => {}),
      );

      await userEvent.click(await screen.findByRole('button', { name: 'Install and add' }));
      await act(async () => {
        await vi.advanceTimersByTimeAsync(20000);
      });

      expect(await screen.findByText(/block list could not be reloaded/)).toBeInTheDocument();
      expect(onInsert).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
    }
  });
});
