import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import type { AssetLink } from '@/types/generated';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import { TemporaryLinks } from './TemporaryLinks';

const LINKS_PATH = '/company/projects/7/assets/3/asset_links';
const URL = 'https://flow.example.com/l/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

const link = (overrides: Partial<AssetLink> = {}): AssetLink => ({
  id: 11,
  purpose: 'Instagram post',
  fetchCount: 0,
  expiresAt: '2026-11-24T10:00:00Z',
  createdAt: '2026-11-24T09:00:00Z',
  lastFetchedAt: null,
  createdByName: 'Ada Lovelace',
  ...overrides,
});

describe('TemporaryLinks', () => {
  it('Create shows the URL once with a copy button and lists the link by purpose and expiry', async () => {
    const user = userEvent.setup();
    const requests: unknown[] = [];
    answerFetch({
      [`GET ${LINKS_PATH}`]: { links: [] },
      [`POST ${LINKS_PATH}`]: (init?: RequestInit) => {
        requests.push(JSON.parse(String(init?.body)));
        return { link: link(), url: URL };
      },
    });
    renderPage(<TemporaryLinks projectId={7} assetId={3} />);
    expect(await screen.findByText('No live links.')).toBeInTheDocument();

    expect(screen.getByRole('button', { name: 'Create link' })).toBeDisabled();
    await user.type(screen.getByLabelText('Purpose'), 'Instagram post');
    await user.click(screen.getByRole('button', { name: 'Create link' }));

    expect(await screen.findByLabelText('New link')).toHaveValue(URL);
    expect(screen.getByRole('button', { name: 'Copy link' })).toBeInTheDocument();
    expect(requests).toEqual([{ purpose: 'Instagram post', ttl_seconds: 3600 }]);
    expect(screen.getByText('Instagram post')).toBeInTheDocument();
    expect(screen.getByText(/Expires .* · 0 fetches/)).toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Dismiss' }));

    expect(screen.queryByLabelText('New link')).not.toBeInTheDocument();
    expect(screen.queryByText(URL)).not.toBeInTheDocument();
    expect(screen.getByText('Instagram post')).toBeInTheDocument();
  });

  it('lists live links without any URL', async () => {
    answerFetch({ [`GET ${LINKS_PATH}`]: { links: [link({ fetchCount: 2 })] } });
    renderPage(<TemporaryLinks projectId={7} assetId={3} />);

    expect(await screen.findByText('Instagram post')).toBeInTheDocument();
    expect(screen.getByText(/2 fetches/)).toBeInTheDocument();
    expect(screen.queryByLabelText('New link')).not.toBeInTheDocument();
  });

  it('Revoke removes it', async () => {
    const user = userEvent.setup();
    const spy = answerFetch({
      [`GET ${LINKS_PATH}`]: { links: [link()] },
      [`DELETE ${LINKS_PATH}/:id`]: new Response(null, { status: 204 }),
    });
    renderPage(<TemporaryLinks projectId={7} assetId={3} />);

    await user.click(await screen.findByRole('button', { name: 'Revoke' }));

    await waitFor(() => expect(screen.queryByText('Instagram post')).not.toBeInTheDocument());
    expect(spy).toHaveBeenCalledWith(`${LINKS_PATH}/11`, expect.objectContaining({ method: 'DELETE' }));
    expect(screen.getByText('No live links.')).toBeInTheDocument();
  });

  it('keeps the link listed and says why when the server refuses to create one', async () => {
    const user = userEvent.setup();
    answerFetch({
      [`GET ${LINKS_PATH}`]: { links: [] },
      [`POST ${LINKS_PATH}`]: new Response(JSON.stringify({ error: 'Too many links.' }), { status: 429 }),
    });
    renderPage(<TemporaryLinks projectId={7} assetId={3} />);
    await screen.findByText('No live links.');

    await user.type(screen.getByLabelText('Purpose'), 'x');
    await user.click(screen.getByRole('button', { name: 'Create link' }));

    expect(await screen.findByText('Too many links.')).toBeInTheDocument();
    expect(screen.queryByLabelText('New link')).not.toBeInTheDocument();
  });
});
