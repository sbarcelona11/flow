import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import ShowPage from './ShowPage';

const version = (overrides = {}) => ({
  version: 2,
  ref: 'acme-corp/billing@2',
  digest: 'a'.repeat(64),
  publishedAt: '2026-11-24T10:00:00Z',
  publishedBy: 'Ada Lovelace',
  state: 'active' as const,
  reason: null,
  installCount: 3,
  installPath: '/company/template_installs/new?namespace=acme-corp&slug=billing&version=2&source=company',
  canManage: true,
  ...overrides,
});

const props = (overrides = {}) => ({
  package: {
    identifier: 'acme-corp/billing',
    name: 'Billing',
    summary: 'Invoices',
    kind: 'api',
    version: 2,
    publishedBy: 'Ada Lovelace',
    contents: {
      workflows: [],
      apiConnectors: [
        { name: 'billing', host: 'api.example.com', operations: [{ label: 'GET /v1/invoices', effect: 'read' }] },
      ],
      modules: [{ ref: 'acme-corp/get-invoice@1', kind: 'block', label: 'Get invoice' }],
    },
    requires: { secrets: [{ name: 'BILLING_TOKEN' }] },
    dependencies: [],
  },
  installPath: '/company/template_installs/new?namespace=acme-corp&slug=billing&version=2&source=company',
  versions: [
    version(),
    version({ version: 1, ref: 'acme-corp/billing@1', state: 'withdrawn', reason: 'Superseded', installPath: null }),
  ],
  ...overrides,
});

describe('Company/Packages/ShowPage', () => {
  it('shows what the package calls, the secret names it needs, the trust and every version with its state', () => {
    renderAuthedPage(<ShowPage />, { props: props() });

    expect(screen.getByText('Your company')).toBeInTheDocument();
    expect(screen.getByText('billing: calls api.example.com')).toBeInTheDocument();
    expect(screen.getByText('GET /v1/invoices · Read')).toBeInTheDocument();
    expect(screen.getByText(/Secrets it names: BILLING_TOKEN/)).toBeInTheDocument();
    expect(screen.getByText('Superseded')).toBeInTheDocument();
    expect(screen.getByText('Withdrawn')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Install version 2' })).toHaveAttribute(
      'href',
      expect.stringContaining('source=company'),
    );
    expect(screen.queryByRole('link', { name: 'Install version 1' })).not.toBeInTheDocument();
  });

  it('revokes with a reason through its own post', async () => {
    renderAuthedPage(<ShowPage />, { props: props() });

    await userEvent.click(screen.getByRole('button', { name: 'Revoke version 2' }));
    const dialog = await screen.findByRole('dialog', { name: 'Revoke version 2' });
    await userEvent.type(within(dialog).getByRole('textbox', { name: 'Reason' }), 'Leaks a token');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Revoke' }));

    expect(router.post).toHaveBeenCalledWith('/company/packages/billing/versions/2/revoke', {
      reason: 'Leaks a token',
    });
  });

  it('withdraws an available version, and offers withdrawing only for one that is available', async () => {
    renderAuthedPage(<ShowPage />, { props: props() });

    expect(screen.queryByRole('button', { name: 'Withdraw version 1' })).not.toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Withdraw version 2' }));
    const dialog = await screen.findByRole('dialog', { name: 'Withdraw version 2' });
    await userEvent.click(within(dialog).getByRole('button', { name: 'Withdraw' }));

    expect(router.post).toHaveBeenCalledWith('/company/packages/billing/versions/2/withdraw', { reason: '' });
  });

  it('offers no way to take a version out of circulation to someone who may not', () => {
    renderAuthedPage(<ShowPage />, { props: props({ versions: [version({ canManage: false })] }) });

    expect(screen.queryByRole('button', { name: /^(Withdraw|Revoke)/ })).not.toBeInTheDocument();
  });

  it('says so when no version can be installed any more', () => {
    renderAuthedPage(<ShowPage />, {
      props: props({
        installPath: null,
        versions: [version({ state: 'revoked', reason: 'Bad', installPath: null, canManage: false })],
      }),
    });

    expect(screen.getByText('No version can be installed')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install' })).not.toBeInTheDocument();
  });

  it('shows text a publisher wrote through the sanitiser', () => {
    renderAuthedPage(<ShowPage />, {
      props: props({ versions: [version({ reason: 'x\nSTRIPE_KEY -> evil.example', canManage: false })] }),
    });

    expect(screen.getByText('x STRIPE_KEY - evil.example')).toBeInTheDocument();
  });
});
