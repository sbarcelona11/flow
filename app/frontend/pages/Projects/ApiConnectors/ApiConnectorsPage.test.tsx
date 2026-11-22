import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildApiConnector } from 'test/factories/apiConnector';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import ApiConnectorsPage from './ApiConnectorsPage';

const project = { id: 7, name: 'Polaris' };

describe('Projects/ApiConnectors/ApiConnectorsPage', () => {
  it('lists the connectors with their host, auth and operation count', () => {
    renderAuthedPage(<ApiConnectorsPage />, {
      props: {
        project,
        apiConnectors: [buildApiConnector({ name: 'billing', authType: 'bearer', operationsCount: 4 })],
        archivedConnectors: [],
      },
    });

    expect(screen.getByText('billing')).toBeInTheDocument();
    expect(screen.getByText('https://api.example.com')).toBeInTheDocument();
    expect(screen.getByText('Bearer token')).toBeInTheDocument();
    expect(screen.getByText('4')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Add REST API' })).toHaveAttribute(
      'href',
      '/company/projects/7/api_connectors/new',
    );
  });

  it('says when a connector was revoked by the publisher of its package', () => {
    renderAuthedPage(<ApiConnectorsPage />, {
      props: {
        project,
        apiConnectors: [buildApiConnector({ name: 'billing', enabled: false, packageRevoked: true })],
        archivedConnectors: [],
      },
    });

    expect(screen.getByText('Revoked by its publisher')).toBeInTheDocument();
  });

  it('shows the REST APIs tab as selected next to MCP servers', () => {
    renderAuthedPage(<ApiConnectorsPage />, {
      props: { project, apiConnectors: [], archivedConnectors: [] },
    });

    expect(screen.getByRole('tab', { name: 'REST APIs' })).toHaveAttribute('aria-selected', 'true');
    expect(screen.getByRole('tab', { name: 'MCP servers' })).toHaveAttribute('aria-selected', 'false');
    expect(screen.getByText('No REST APIs configured')).toBeInTheDocument();
  });

  it('archives a connector and restores an archived one', async () => {
    renderAuthedPage(<ApiConnectorsPage />, {
      props: {
        project,
        apiConnectors: [buildApiConnector({ id: 3, name: 'billing' })],
        archivedConnectors: [buildApiConnector({ id: 4, name: 'old_api', archivedAt: '2026-01-01T00:00:00Z' })],
      },
    });

    await userEvent.click(screen.getByRole('button', { name: 'Archive billing' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/7/api_connectors/3/archive');

    await userEvent.click(screen.getByRole('radio', { name: /Archived/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Restore old_api' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/7/api_connectors/4/unarchive');
  });

  it('opens the Add a REST service wizard and keeps adding one by hand', async () => {
    renderAuthedPage(<ApiConnectorsPage />, {
      props: { project, apiConnectors: [], archivedConnectors: [], configItemNames: ['STRIPE_KEY'] },
    });

    expect(screen.getByRole('link', { name: 'Add REST API' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Add a REST service' }));

    const dialog = await screen.findByRole('dialog', { name: 'Add a REST service' });
    expect(within(dialog).getByRole('heading', { name: 'Where is the API described?' })).toBeInTheDocument();
  });

  it('offers publishing to the company catalog only when the server says this person can', () => {
    const { unmount } = renderAuthedPage(<ApiConnectorsPage />, {
      props: { project, apiConnectors: [], archivedConnectors: [], canPublish: true },
    });
    expect(screen.getByRole('button', { name: 'Publish to company catalog' })).toBeInTheDocument();
    unmount();

    renderAuthedPage(<ApiConnectorsPage />, {
      props: { project, apiConnectors: [], archivedConnectors: [], canPublish: false },
    });
    expect(screen.queryByRole('button', { name: 'Publish to company catalog' })).not.toBeInTheDocument();
  });
});
