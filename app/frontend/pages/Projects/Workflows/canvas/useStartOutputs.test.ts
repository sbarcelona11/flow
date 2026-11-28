import { describe, expect, it, vi } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';
import { act, renderHook, waitFor } from 'test/renderPage';

import { useStartOutputs } from './useStartOutputs';

const ROUTE = 'GET /api/v1/projects/1/workflows/5/triggers/outputs';
const output = { key: 'fired_at', type: 'aixle/datetime@1', label: 'When the schedule fired', triggers: ['schedule'] };

describe('Projects/Workflows/canvas/useStartOutputs', () => {
  it('asks nothing until enabled, then reads the outputs', async () => {
    const fetchSpy = answerFetch({ [ROUTE]: { outputs: [output] } });
    const { result, rerender } = renderHook(({ on }) => useStartOutputs(1, 5, on), { initialProps: { on: false } });

    expect(result.current.outputs).toBeUndefined();
    expect(fetchSpy).not.toHaveBeenCalled();

    rerender({ on: true });
    await waitFor(() => expect(result.current.outputs).toEqual([output]));
  });

  it('reads again when enabled again, keeping the last outputs while disabled', async () => {
    const answers = [{ outputs: [output] }, { outputs: [] }];
    const fetchSpy = answerFetch({ [ROUTE]: () => answers.shift() });
    const { result, rerender } = renderHook(({ on }) => useStartOutputs(1, 5, on), { initialProps: { on: true } });
    await waitFor(() => expect(result.current.outputs).toEqual([output]));

    rerender({ on: false });
    expect(result.current.outputs).toEqual([output]);
    rerender({ on: true });

    await waitFor(() => expect(result.current.outputs).toEqual([]));
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('reports a failed first load, and retry reads again', async () => {
    const answers = [() => jsonResponse({ error: 'down' }, 500), () => jsonResponse({ outputs: [output] })];
    answerFetch({ [ROUTE]: () => answers.shift()?.() });
    const { result } = renderHook(() => useStartOutputs(1, 5, true));

    await waitFor(() => expect(result.current).toMatchObject({ outputs: undefined, failed: true }));
    act(() => result.current.retry());
    await waitFor(() => expect(result.current).toMatchObject({ outputs: [output], failed: false }));
  });

  it('keeps the last good outputs when a refetch fails', async () => {
    const answers = [() => jsonResponse({ outputs: [output] }), () => jsonResponse({ error: 'down' }, 500)];
    const fetchSpy = answerFetch({ [ROUTE]: () => answers.shift()?.() });
    const { result, rerender } = renderHook(({ on }) => useStartOutputs(1, 5, on), { initialProps: { on: true } });
    await waitFor(() => expect(result.current.outputs).toEqual([output]));

    rerender({ on: false });
    rerender({ on: true });

    await waitFor(() => expect(fetchSpy).toHaveBeenCalledTimes(2));
    await act(async () => {
      await Promise.resolve();
    });
    expect(result.current).toMatchObject({ outputs: [output], failed: false });
  });

  it('ignores an answer that arrives after the workflow changed, and starts empty for the new one', async () => {
    let release: (value: Response) => void = () => {};
    const slow = new Promise<Response>((resolve) => (release = resolve));
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) =>
      String(input).includes('/workflows/5/') ? slow : jsonResponse({ outputs: [] }),
    );
    const { result, rerender } = renderHook(({ id }) => useStartOutputs(1, id, true), { initialProps: { id: 5 } });

    rerender({ id: 6 });
    await waitFor(() => expect(result.current.outputs).toEqual([]));
    await act(async () => release(jsonResponse({ outputs: [output] })));

    expect(result.current.outputs).toEqual([]);
    rerender({ id: 5 });
    expect(result.current.outputs).toBeUndefined();
  });

  it('asks nothing without a project', () => {
    const fetchSpy = answerFetch({});
    const { result } = renderHook(() => useStartOutputs(null, 5, true));

    expect(result.current.outputs).toBeUndefined();
    expect(fetchSpy).not.toHaveBeenCalled();
  });
});
