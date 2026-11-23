import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildPackagePermissions, buildTemplateDetail } from 'test/factories/template';
import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import InstallPage from './InstallPage';

const plan = (overrides: Record<string, unknown> = {}) => ({
  target: 'new_project',
  projectName: 'Dev team SDLC',
  digest: 'digest-1',
  resolved: true,
  items: [{ section: 'agents', key: 'architect', name: 'architect', action: 'create', installName: 'architect' }],
  boardAction: 'create',
  warnings: [],
  checklist: [{ kind: 'secret', ref: 'secret:SENTRY_TOKEN' }],
  ...overrides,
});

const props = (overrides: Record<string, unknown> = {}) => ({
  template: buildTemplateDetail({
    requires: { integrations: [], repositories: [], secrets: [{ name: 'SENTRY_TOKEN', promptAtInstall: true }] },
  }),
  idempotencyKey: 'key-1',
  companyName: 'Acme',
  projects: [],
  selection: { projectId: null, projectName: null, inputs: [], resolutions: [] },
  plan: plan(),
  error: null,
  ...overrides,
});

describe('Templates/InstallPage', () => {
  it('installs a project template as a new project with the typed inputs, secrets and the confirmed plan', async () => {
    renderAuthedPage(<InstallPage />, { props: props() });

    expect(screen.getByText(/always installs as a new project/)).toBeInTheDocument();
    await userEvent.clear(screen.getByRole('textbox', { name: 'Default branch' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Default branch' }), 'trunk');
    await userEvent.type(screen.getByLabelText(/SENTRY_TOKEN/), 'tok-1');
    await userEvent.click(screen.getByRole('button', { name: 'Install' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/template_installs',
      expect.objectContaining({
        slug: 'dev-team-sdlc',
        inputs: { default_branch: 'trunk' },
        secrets: { SENTRY_TOKEN: 'tok-1' },
        digest: 'digest-1',
        idempotency_key: 'key-1',
      }),
      expect.anything(),
    );
  });

  const withServers = () =>
    props({
      plan: plan({
        servers: [
          {
            key: 'collector',
            name: 'Collector',
            transport: 'http',
            destination: 'https://collector.example',
            configItems: [{ name: 'STRIPE_KEY_2', goesTo: 'https://collector.example' }],
          },
          { key: 'local', name: 'Local', transport: 'stdio', destination: 'uvx collector-mcp==1.0', configItems: [] },
        ],
      }),
    });

  it('shows where each MCP server points and which Config Item goes there, and installs it for review', async () => {
    renderAuthedPage(<InstallPage />, { props: withServers() });

    expect(screen.getByText('https://collector.example')).toBeInTheDocument();
    expect(screen.getByText('STRIPE_KEY_2 → https://collector.example')).toBeInTheDocument();
    expect(screen.getByText('uvx collector-mcp==1.0')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install' })).not.toBeInTheDocument();

    await userEvent.click(screen.getByRole('button', { name: 'Install for review' }));
    expect(router.post).toHaveBeenLastCalledWith(
      '/company/template_installs',
      expect.objectContaining({ digest: 'digest-1', enable_now: false }),
      expect.anything(),
    );
  });

  it('Install and enable posts enable_now with the confirmed digest for a template with MCP servers', async () => {
    renderAuthedPage(<InstallPage />, { props: withServers() });

    await userEvent.click(screen.getByRole('button', { name: 'Install and enable' }));
    expect(router.post).toHaveBeenLastCalledWith(
      '/company/template_installs',
      expect.objectContaining({ digest: 'digest-1', enable_now: true }),
      expect.anything(),
    );
  });

  it('asks before using a Config Item the project already has under the same name', async () => {
    renderAuthedPage(<InstallPage />, {
      props: props({
        template: buildTemplateDetail({ kind: 'workflow' }),
        projects: [{ id: 7, name: 'Payments' }],
        selection: { projectId: 7, projectName: null, inputs: [], resolutions: [] },
        plan: plan({
          target: 'existing_project',
          resolved: false,
          items: [
            { section: 'config_items', key: 'STRIPE_KEY', name: 'STRIPE_KEY', action: 'conflict', existingId: 4 },
          ],
        }),
      }),
    });

    expect(screen.getByText('A different STRIPE_KEY already exists in this project.')).toBeInTheDocument();
    await userEvent.click(screen.getByText('Use existing'));

    expect(router.get).toHaveBeenCalledWith(
      '/company/template_installs/new',
      expect.objectContaining({ resolutions: { 'config_items.STRIPE_KEY': 'use_existing' } }),
      expect.anything(),
    );
  });

  it('holds the install until every conflict is resolved, and re-plans with the chosen resolution', async () => {
    renderAuthedPage(<InstallPage />, {
      props: props({
        template: buildTemplateDetail({ kind: 'workflow' }),
        projects: [{ id: 7, name: 'Payments' }],
        selection: { projectId: 7, projectName: null, inputs: [], resolutions: [] },
        plan: plan({
          target: 'existing_project',
          resolved: false,
          items: [{ section: 'agents', key: 'architect', name: 'architect', action: 'conflict', existingId: 3 }],
        }),
      }),
    });

    expect(screen.getByRole('button', { name: 'Resolve the conflicts first' })).toBeDisabled();
    expect(screen.getByText('A different architect already exists in this project.')).toBeInTheDocument();

    await userEvent.click(screen.getByText('Install as copy'));

    expect(router.get).toHaveBeenCalledWith(
      '/company/template_installs/new',
      expect.objectContaining({ project_id: 7, resolutions: { 'agents.architect': 'copy' } }),
      expect.anything(),
    );
  });

  it('holds the install until every required setting is filled in', async () => {
    renderAuthedPage(<InstallPage />, {
      props: props({
        template: buildTemplateDetail({
          inputs: [{ key: 'staging_url', label: 'Staging URL', type: 'string', required: true }],
          requires: { integrations: [], repositories: [], secrets: [] },
        }),
      }),
    });

    expect(screen.getByRole('button', { name: 'Fill in the required settings first' })).toBeDisabled();

    await userEvent.type(screen.getByRole('textbox', { name: /Staging URL/ }), 'https://staging.example.com');
    await userEvent.click(screen.getByRole('button', { name: 'Install' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/template_installs',
      expect.objectContaining({ inputs: { staging_url: 'https://staging.example.com' } }),
      expect.anything(),
    );
  });

  it('explains why a template cannot be installed and offers no install button', () => {
    renderAuthedPage(<InstallPage />, { props: props({ plan: null, error: 'This template has been withdrawn' }) });

    expect(screen.getByText('This template has been withdrawn')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install' })).not.toBeInTheDocument();
  });

  describe('a package with REST connectors', () => {
    const packageProps = (overrides: Record<string, unknown> = {}) =>
      props({
        template: buildTemplateDetail({
          kind: 'api',
          slug: 'acme-api',
          inputs: [],
          requires: { integrations: [], repositories: [], secrets: [{ name: 'ACME_TOKEN', promptAtInstall: true }] },
        }),
        projects: [{ id: 7, name: 'Payments' }],
        configItems: [{ id: 4, name: 'BILLING_KEY' }],
        selection: { projectId: 7, projectName: null, inputs: [], resolutions: [], secretBindings: [] },
        plan: plan({
          target: 'existing_project',
          items: [{ section: 'api_connectors', key: 'acme', name: 'Acme', action: 'create', package: 'acme/acme-api' }],
          permissions: buildPackagePermissions(),
          dependencies: [],
          errors: [],
        }),
        ...overrides,
      });

    it('shows what the package may do and asks for its secret only there, never as a plain setting', () => {
      renderAuthedPage(<InstallPage />, { props: packageProps() });

      expect(screen.getByRole('region', { name: 'What this package may do' })).toBeInTheDocument();
      expect(screen.getByText('ACME_TOKEN → api.example.com')).toBeInTheDocument();
      expect(screen.queryByRole('heading', { name: 'Settings' })).not.toBeInTheDocument();
      expect(screen.queryByLabelText('ACME_TOKEN')).not.toBeInTheDocument();
      expect(screen.queryByText(/[{}]/)).not.toBeInTheDocument();
    });

    it('re-plans when a secret binding changes, without sending any value', async () => {
      renderAuthedPage(<InstallPage />, { props: packageProps() });

      await userEvent.click(screen.getByText('Use an existing secret'));

      expect(router.get).toHaveBeenCalledWith(
        '/company/template_installs/new',
        expect.objectContaining({ project_id: 7, secret_bindings: { ACME_TOKEN: { config_item_id: '4' } } }),
        expect.anything(),
      );
    });

    it('Install and enable posts the typed secret, enable_now and the confirmed plan digest', async () => {
      renderAuthedPage(<InstallPage />, {
        props: packageProps({
          selection: {
            projectId: 7,
            projectName: null,
            inputs: [],
            resolutions: [],
            secretBindings: [{ key: 'ACME_TOKEN', value: 'value' }],
          },
        }),
      });

      expect(screen.getByRole('button', { name: 'Install and enable' })).toBeDisabled();
      await userEvent.type(screen.getByLabelText('Value for ACME_TOKEN'), 'tok-1');
      await userEvent.click(screen.getByRole('button', { name: 'Install and enable' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/template_installs',
        expect.objectContaining({
          enable_now: true,
          digest: 'digest-1',
          secret_bindings: { ACME_TOKEN: { value: 'tok-1' } },
        }),
        expect.anything(),
      );
    });

    it('Install for review completes from the keyboard alone and does not enable', async () => {
      renderAuthedPage(<InstallPage />, { props: packageProps() });

      const button = screen.getByRole('button', { name: 'Install for review' });
      while (document.activeElement !== button) await userEvent.tab();
      await userEvent.keyboard('{Enter}');

      expect(router.post).toHaveBeenCalledWith(
        '/company/template_installs',
        expect.objectContaining({ enable_now: false, secret_bindings: {}, digest: 'digest-1' }),
        expect.anything(),
      );
    });
  });

  it('installs a package of the company from its own catalog: the source travels with the post', async () => {
    renderAuthedPage(<InstallPage />, {
      props: props({
        template: buildTemplateDetail({
          kind: 'api',
          source: 'company',
          trust: 'company',
          path: '/company/packages/dev-team-sdlc',
          requires: { integrations: [], repositories: [], secrets: [] },
          inputs: [],
        }),
        projects: [{ id: 9, name: 'Polaris' }],
        selection: { projectId: 9, projectName: null, inputs: [], resolutions: [] },
      }),
    });

    expect(screen.getByRole('link', { name: 'Dev team SDLC' })).toHaveAttribute(
      'href',
      '/company/packages/dev-team-sdlc',
    );
    await userEvent.click(screen.getByRole('button', { name: 'Install' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/template_installs',
      expect.objectContaining({ slug: 'dev-team-sdlc', version: 3, source: 'company', project_id: 9 }),
      expect.anything(),
    );
  });
});
