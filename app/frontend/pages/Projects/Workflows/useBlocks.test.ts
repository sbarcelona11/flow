import { describe, expect, it, vi } from 'vitest';

import { buildBlock } from 'test/factories/moduleBlock';
import { jsonResponse, unansweredFetch } from 'test/fetchStub';
import { act, renderHook, waitFor } from 'test/renderPage';

import { newerVersion, useBlocks } from './useBlocks';

describe('Projects/Workflows/useBlocks', () => {
  it('keeps the blocks it had when a reload fails', async () => {
    const answers = [() => jsonResponse([buildBlock()]), () => jsonResponse({ error: 'down' }, 500)];
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const answer = answers.shift();
      return answer ? answer() : unansweredFetch(input, init);
    });
    const { result } = renderHook(() => useBlocks(7, true));
    await waitFor(() => expect(result.current.status).toBe('ready'));

    act(() => result.current.reload?.());

    await waitFor(() => expect(result.current.status).toBe('error'));
    expect(result.current.blocks).toHaveLength(1);
  });
});

describe('Projects/Workflows/useBlocks: newerVersion', () => {
  const at = (version: number, overrides = {}) => buildBlock({ key: `acme/items@${version}`, ...overrides });

  it('answers the newest valid version of the same block, not an invalid or another block', () => {
    const blocks = [at(1), at(2), at(10), at(11, { status: 'invalid' }), buildBlock({ key: 'acme/other@12' })];

    expect(newerVersion(blocks, 'acme/items@1')?.key).toBe('acme/items@10');
    expect(newerVersion(blocks, 'acme/items@10')).toBeNull();
  });
});
