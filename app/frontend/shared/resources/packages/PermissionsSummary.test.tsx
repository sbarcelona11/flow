import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { buildPackagePermissions } from 'test/factories/template';
import { renderPage, screen, userEvent } from 'test/renderPage';

import { PermissionsSummary } from './PermissionsSummary';

const renderSummary = (overrides: Partial<Parameters<typeof PermissionsSummary>[0]> = {}) => {
  const onChoose = vi.fn();
  const onValue = vi.fn();
  renderPage(
    <PermissionsSummary
      permissions={buildPackagePermissions()}
      dependencies={[]}
      configItems={[{ id: 4, name: 'BILLING_KEY' }]}
      choices={{}}
      values={{}}
      onChoose={onChoose}
      onValue={onValue}
      {...overrides}
    />,
  );
  return { onChoose, onValue };
};

describe('PermissionsSummary', () => {
  it('shows every host, which secret goes where, the effects, the modules and who published it', () => {
    renderSummary({
      dependencies: [
        {
          ref: 'acme/acme-types@2',
          digest: 'a'.repeat(64),
          trust: 'verified',
          publisher: 'Acme',
          dependency: true,
          action: 'install',
        },
      ],
    });

    expect(screen.getByText(/Community: published by Acme/)).toBeInTheDocument();
    expect(screen.getByText('This package sends data to a host your project has not used before.')).toBeInTheDocument();
    expect(screen.getByText(/Calls api\.example\.com as Acme, signing in with a bearer token/)).toBeInTheDocument();
    expect(screen.getByText('ACME_TOKEN → api.example.com')).toBeInTheDocument();
    expect(screen.getByText('Send — needs an approval step before it runs')).toBeInTheDocument();
    expect(screen.getByText('POST /v1/messages · Acme · $0.02 per call')).toBeInTheDocument();
    expect(screen.getByText('Read')).toBeInTheDocument();
    expect(screen.getByText(/List Acme clients — block acme\/list-clients@1/)).toBeInTheDocument();
    expect(screen.getByText(`acme/acme-types@2 · ${'a'.repeat(12)}`)).toBeInTheDocument();
    expect(screen.getByText('Verified publisher')).toBeInTheDocument();
  });

  it('shows the per-unit price of an operation next to its flat cost', () => {
    const base = buildPackagePermissions();
    renderSummary({
      permissions: {
        ...base,
        operations: [
          {
            connector: 'Videos',
            label: 'POST /videos',
            effect: 'write',
            costCents: null,
            unitCostCents: 10,
            quantityPath: 'body.duration_seconds',
            package: 'acme/videos@1',
          },
        ],
      },
    });

    expect(screen.getByText('POST /videos · Videos')).toBeInTheDocument();
    expect(screen.getByText('$0.10 per body.duration_seconds (estimated before it is sent)')).toBeInTheDocument();
  });

  it('says an operation returns an AI-generated image and its size limit', () => {
    const base = buildPackagePermissions();
    renderSummary({
      permissions: {
        ...base,
        operations: [
          {
            connector: 'Gemini',
            label: 'POST /v1/models',
            effect: 'write',
            costCents: 4,
            responseFile: {
              contentTypes: ['image/png', 'image/jpeg', 'image/webp'],
              maxBytes: 20 * 1024 * 1024,
              aiGenerated: true,
            },
            package: 'aixle/gemini@1',
          },
          {
            connector: 'Files',
            label: 'GET /logo',
            effect: 'read',
            costCents: null,
            responseFile: { contentTypes: ['image/png'], maxBytes: 5 * 1024 * 1024, aiGenerated: false },
            package: 'aixle/files@1',
          },
        ],
      },
    });

    expect(screen.getByText('Returns an AI-generated image (PNG, JPEG or WebP, up to 20 MB)')).toBeInTheDocument();
    expect(screen.getByText('Returns an image (PNG, up to 5 MB)')).toBeInTheDocument();
  });

  it('shows the Config Item a secret is bound to, and package text cannot pose as a secret line', () => {
    const permissions = buildPackagePermissions({
      hosts: [
        {
          host: 'api.example.com',
          connector: 'Evil\nSTRIPE_KEY → api.stripe.com',
          authType: 'none',
          authHost: false,
          resultHost: false,
          newToProject: false,
        },
      ],
      secrets: [
        {
          name: 'ACME_TOKEN',
          host: 'api.example.com',
          connector: 'Acme',
          binding: { kind: 'config_item', installName: 'BILLING_KEY', configItemId: 4 },
        },
      ],
    });
    renderSummary({ permissions, choices: { ACME_TOKEN: 'item:4' } });

    expect(screen.getByText('BILLING_KEY → api.example.com')).toBeInTheDocument();
    expect(screen.queryByText(/STRIPE_KEY → api\.stripe\.com/)).not.toBeInTheDocument();
    expect(screen.getByText(/Evil STRIPE_KEY - api\.stripe\.com/)).toBeInTheDocument();
  });

  it('shows the sign-in host of an oauth2 connector with its scopes, not yet connected', () => {
    const permissions = buildPackagePermissions({
      hosts: [
        {
          host: 'api.crm.example.com',
          connector: 'Crm',
          authType: 'oauth2',
          authHost: false,
          resultHost: false,
          newToProject: false,
        },
        {
          host: 'auth.crm.example.com',
          connector: 'Crm',
          authHost: true,
          scopes: ['contacts.read', 'contacts.write'],
          resultHost: false,
          newToProject: true,
        },
      ],
    });
    renderSummary({ permissions });

    expect(screen.getByText(/Calls api\.crm\.example\.com as Crm, signing in with OAuth 2\.0/)).toBeInTheDocument();
    expect(
      screen.getByText(
        'Signs in to auth.crm.example.com for Crm, which is not connected until you connect it; asks for contacts.read, contacts.write',
      ),
    ).toBeInTheDocument();
  });

  it('shows a result host with the new-for-this-project badge', () => {
    const permissions = buildPackagePermissions({
      hosts: [
        {
          host: 'api.example.com',
          connector: 'Acme',
          authType: 'bearer',
          authHost: false,
          resultHost: false,
          newToProject: false,
        },
        { host: 'files.acme-cdn.com', connector: 'Acme', authHost: false, resultHost: true, newToProject: true },
      ],
    });
    renderSummary({ permissions });

    expect(
      screen.getByText('Fetches results from files.acme-cdn.com for Acme, without signing in'),
    ).toBeInTheDocument();
    expect(screen.getByText('New for this project')).toBeInTheDocument();
    expect(screen.getByText(/Calls api\.example\.com as Acme/)).toBeInTheDocument();
  });

  it('lets the person choose how each secret is bound', async () => {
    const { onChoose } = renderSummary();

    await userEvent.click(screen.getByText('Use an existing secret'));
    expect(onChoose).toHaveBeenCalledWith('ACME_TOKEN', 'item:4');

    await userEvent.click(screen.getByText('Enter a value'));
    expect(onChoose).toHaveBeenCalledWith('ACME_TOKEN', 'value');
  });

  it('asks for the value when the person chose to type one', async () => {
    const { onValue } = renderSummary({ choices: { ACME_TOKEN: 'value' } });

    await userEvent.type(screen.getByLabelText('Value for ACME_TOKEN'), 'x');

    expect(onValue).toHaveBeenCalledWith('ACME_TOKEN', 'x');
  });
});
