import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import UpgradePage, { type UpgradePlan } from './UpgradePage';

const plan = (overrides: Partial<UpgradePlan> = {}): UpgradePlan => ({
  from: 'acme/px-api@1',
  to: 'acme/px-api@2',
  version: 2,
  digest: 'plan-digest',
  blockers: [],
  callouts: [
    { kind: 'host_changed', message: 'Px API calls api2.example.com instead of api.example.com' },
    { kind: 'secret_destination', message: 'PX_TOKEN would be sent to api2.example.com instead of api.example.com' },
  ],
  affectedSteps: [
    {
      workflowId: 1,
      workflow: 'Weekly',
      stepId: 7,
      step: 'List',
      from: 'acme/list-items@1',
      to: 'acme/list-items@2',
      breaking: true,
    },
  ],
  connectors: [
    {
      key: 'px',
      name: 'Px API',
      action: 'update',
      hostFrom: 'api.example.com',
      hostTo: 'api2.example.com',
      changes: ['Calls api2.example.com instead of api.example.com'],
      operations: [
        {
          name: 'archive_item',
          action: 'add',
          label: 'POST /items/archive',
          effectTo: 'irreversible',
          changes: ['Added'],
        },
      ],
    },
  ],
  secrets: [
    {
      id: 'px.config_item_name',
      connector: 'Px API',
      name: 'PX_TOKEN',
      item: 'PX_TOKEN',
      fallback: 'PX_TOKEN_2',
      hostFrom: 'api.example.com',
      hostTo: 'api2.example.com',
      status: 'confirm',
    },
  ],
  modules: [
    {
      ref: 'acme/list-items@2',
      kind: 'block',
      label: 'List items',
      action: 'create',
      previous: 'acme/list-items@1',
      diff: {
        breaking: true,
        changes: [
          { kind: 'in_removed', name: 'client', from: 'aixle/string@1', to: null, breaking: true },
          { kind: 'setting_now_required', name: 'limit', from: null, to: null, breaking: true },
        ],
      },
    },
  ],
  ...overrides,
});

const props = (overrides: Partial<UpgradePlan> = {}, error: string | null = null) => ({
  install: { id: 9, name: 'Px', ref: 'acme/px-api@1', version: 1 },
  plan: plan(overrides),
  error,
  paths: {
    install: '/company/projects/5/template_installs/9',
    apply: '/company/projects/5/template_installs/9/upgrade',
  },
});

describe('Projects/TemplateInstalls/UpgradePage', () => {
  it('shows the host change, the secret pair, the port diff in words and the steps that stay', () => {
    renderAuthedPage(<UpgradePage />, { props: props() });

    expect(screen.getByText('Px API calls api2.example.com instead of api.example.com')).toBeInTheDocument();
    expect(screen.getByLabelText('Send PX_TOKEN → api2.example.com')).not.toBeChecked();
    expect(
      screen.getByText('Compared with acme/list-items@1: Input client was removed; Setting limit is now required.'),
    ).toBeInTheDocument();
    expect(screen.getByText('Weekly / List: acme/list-items@1 (the new version may not fit)')).toBeInTheDocument();
    expect(screen.getByText(/Effect: Irreversible/)).toBeInTheDocument();
  });

  it('applies only once the callouts are acknowledged, posting the digest and the confirmed secrets', async () => {
    renderAuthedPage(<UpgradePage />, { props: props() });
    const apply = screen.getByRole('button', { name: 'Apply the upgrade' });

    expect(apply).toBeDisabled();
    await userEvent.click(screen.getByLabelText('Send PX_TOKEN → api2.example.com'));
    await userEvent.click(screen.getByLabelText('I have looked at the changes called out above'));
    await userEvent.click(apply);

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/5/template_installs/9/upgrade',
      { version: 2, digest: 'plan-digest', acknowledged: '1', confirmed_secrets: ['px.config_item_name'] },
      expect.anything(),
    );
  });

  it('lists what blocks the upgrade and offers no apply', () => {
    renderAuthedPage(<UpgradePage />, {
      props: props({ blockers: ['Weekly / List targets Px API / create_item, which version 2 removes'] }),
    });

    expect(screen.getByText("This upgrade can't be applied yet")).toBeInTheDocument();
    expect(screen.getByText('Weekly / List targets Px API / create_item, which version 2 removes')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Apply the upgrade' })).toBeDisabled();
  });

  it('shows package text as one plain line, so it cannot pose as a secret pair', () => {
    renderAuthedPage(<UpgradePage />, {
      props: props({
        callouts: [{ kind: 'local_edit', message: 'Px\nAPI was changed -> evil.example.com' }],
      }),
    });

    expect(screen.getByText('Px API was changed - evil.example.com')).toBeInTheDocument();
  });
});
