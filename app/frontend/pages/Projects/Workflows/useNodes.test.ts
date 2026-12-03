import { describe, expect, it } from 'vitest';

import type { Node } from '@/types/generated';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { act, renderHook, waitFor } from 'test/renderPage';

import { useNodes } from './useNodes';

const node: Node = {
  id: 'action:transform',
  name: 'Transform data',
  category: 'Data',
  origin: 'core',
  inPorts: {},
  outPorts: {},
  settings: {},
  effect: 'read',
  connection: null,
};

describe('Projects/Workflows/useNodes', () => {
  it('fetches the nodes once', async () => {
    const spy = answerFetch({ 'GET /api/v1/projects/7/nodes': { nodes: [node] } });
    const { result, rerender } = renderHook(() => useNodes(7, true));

    expect(result.current.status).toBe('loading');
    await waitFor(() => expect(result.current).toEqual({ nodes: [node], status: 'ready' }));
    rerender();
    expect(spy).toHaveBeenCalledTimes(1);
  });

  it('gives no nodes for a response that is not the { nodes } envelope', async () => {
    const spy = answerFetch({ 'GET /api/v1/projects/7/nodes': [node] });
    const { result } = renderHook(() => useNodes(7, true));

    await waitFor(() => expect(spy).toHaveBeenCalledTimes(1));
    // The stubbed fetch settles through microtasks only, so one macrotask turn runs the hook's whole chain.
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
    expect(result.current).toEqual({ nodes: [], status: 'ready' });
  });

  it('gives an empty list on failure and fetches nothing while disabled', async () => {
    const spy = answerFetch({ '/api/v1/projects/7/nodes': jsonResponse({ error: 'down' }, 500) });
    const view = renderHook(() => useNodes(7, false));
    expect(spy).not.toHaveBeenCalled();
    expect(view.result.current).toEqual({ nodes: [], status: 'idle' });

    const { result } = renderHook(() => useNodes(7, true));
    await waitFor(() => expect(result.current).toEqual({ nodes: [], status: 'error' }));
    expect(spy).toHaveBeenCalledTimes(1);
  });
});
