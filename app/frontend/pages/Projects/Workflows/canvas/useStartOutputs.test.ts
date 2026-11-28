import { describe, expect, it } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderHook, waitFor } from 'test/renderPage';

import { useStartOutputs } from './useStartOutputs';

const ROUTE = 'GET /api/v1/projects/1/workflows/5/triggers/outputs';
const output = { key: 'fired_at', type: 'aixle/datetime@1', label: 'When the schedule fired', triggers: ['schedule'] };

describe('Projects/Workflows/canvas/useStartOutputs', () => {
  it('asks nothing until enabled, then reads the outputs', async () => {
    const fetchSpy = answerFetch({ [ROUTE]: { outputs: [output] } });
    const { result, rerender } = renderHook(({ on }) => useStartOutputs(1, 5, on), { initialProps: { on: false } });

    expect(result.current).toBeUndefined();
    expect(fetchSpy).not.toHaveBeenCalled();

    rerender({ on: true });
    await waitFor(() => expect(result.current).toEqual([output]));
  });

  it('reads again when it is enabled again, so edited triggers show', async () => {
    const answers = [{ outputs: [output] }, { outputs: [] }];
    const fetchSpy = answerFetch({ [ROUTE]: () => answers.shift() });
    const { result, rerender } = renderHook(({ on }) => useStartOutputs(1, 5, on), { initialProps: { on: true } });
    await waitFor(() => expect(result.current).toEqual([output]));

    rerender({ on: false });
    rerender({ on: true });

    await waitFor(() => expect(result.current).toEqual([]));
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('gives no outputs when the request fails', async () => {
    answerFetch({ [ROUTE]: () => jsonResponse({ error: 'down' }, 500) });
    const { result } = renderHook(() => useStartOutputs(1, 5, true));

    await waitFor(() => expect(result.current).toEqual([]));
  });
});
