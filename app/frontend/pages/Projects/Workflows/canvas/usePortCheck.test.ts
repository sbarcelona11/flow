import { act, renderHook } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';

import { usePortCheck } from './usePortCheck';

const ROUTE = 'POST /api/v1/projects/1/blocks/port_check';
const STRING = 'aixle/string@1';
const NUMBER = 'aixle/number@1';

describe('usePortCheck', () => {
  it('sends the json_argument mode with the pair and caches it apart from the same pair read as text', async () => {
    const fetchSpy = answerFetch({
      [ROUTE]: {
        verdicts: [
          { ok: false, reason: 'read as data', note: null },
          { ok: true, reason: null, note: null },
        ],
      },
    });
    const { result } = renderHook(() => usePortCheck(1));
    const asData = { from: 'aixle/record@1', to: STRING, file: 'rows.json', jsonArgument: true };
    const asText = { from: 'aixle/record@1', to: STRING, file: 'rows.json' };

    await act(async () => {
      result.current.prefetch([asData, asText]);
      await result.current.ensure(asText);
    });

    expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body)).pairs).toEqual([
      { from: 'aixle/record@1', to: STRING, file: 'rows.json', json_argument: true },
      asText,
    ]);
    expect(result.current.verdict(asData)?.ok).toBe(false);
    expect(result.current.verdict(asText)?.ok).toBe(true);
  });

  it('sends one batched request and serves repeated verdicts from the cache', async () => {
    const fetchSpy = answerFetch({
      [ROUTE]: {
        verdicts: [
          { ok: true, reason: null, note: null },
          { ok: false, reason: 'This input takes a number, but the output is a text.', note: null },
        ],
      },
    });
    const { result } = renderHook(() => usePortCheck(1));
    const fits = { from: STRING, to: STRING };
    const misfits = { from: STRING, to: NUMBER };

    expect(result.current.verdict(fits)).toBeUndefined();
    await act(async () => {
      result.current.prefetch([fits, misfits, fits]);
      await result.current.ensure(misfits);
    });

    expect(fetchSpy).toHaveBeenCalledTimes(1);
    expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body))).toEqual({ pairs: [fits, misfits] });
    expect(result.current.verdict(fits)).toEqual({ ok: true, reason: null, note: null });
    expect(result.current.verdict(misfits)?.reason).toBe('This input takes a number, but the output is a text.');
    expect(await result.current.ensure(fits)).toEqual({ ok: true, reason: null, note: null });
    expect(fetchSpy).toHaveBeenCalledTimes(1);
  });

  it('does not cache a failed request', async () => {
    let healthy = false;
    const fetchSpy = answerFetch({
      [ROUTE]: () =>
        healthy ? { verdicts: [{ ok: true, reason: null, note: null }] } : jsonResponse({ error: 'down' }, 500),
    });
    const { result } = renderHook(() => usePortCheck(1));
    const pair = { from: STRING, to: STRING };

    const failed = await result.current.ensure(pair);
    expect(failed).toEqual({ ok: false, reason: 'The type check could not be reached. Try again.', note: null });
    expect(result.current.verdict(pair)).toBeUndefined();

    healthy = true;
    expect((await result.current.ensure(pair)).ok).toBe(true);
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('asks again for another project and keeps no answer of the first', async () => {
    const fetchSpy = answerFetch({
      [ROUTE]: { verdicts: [{ ok: true, reason: null, note: null }] },
      'POST /api/v1/projects/2/blocks/port_check': { verdicts: [{ ok: false, reason: 'no', note: null }] },
    });
    const { result, rerender } = renderHook(({ id }) => usePortCheck(id), { initialProps: { id: 1 } });
    const pair = { from: STRING, to: STRING };

    await result.current.ensure(pair);
    rerender({ id: 2 });

    expect(result.current.verdict(pair)).toBeUndefined();
    expect((await result.current.ensure(pair)).ok).toBe(false);
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });

  it('says the check is busy when the server is rate limiting, and unreachable when the network fails', async () => {
    answerFetch({ [ROUTE]: jsonResponse({ error: 'slow down' }, 429) });
    const { result } = renderHook(() => usePortCheck(1));
    expect((await result.current.ensure({ from: STRING, to: STRING })).reason).toBe(
      'The type check is busy. Try again in a moment.',
    );

    vi.spyOn(globalThis, 'fetch').mockRejectedValue(new TypeError('offline'));
    expect((await result.current.ensure({ from: STRING, to: NUMBER })).reason).toBe(
      'The type check could not be reached. Try again.',
    );
  });

  it('asks nothing without a project', async () => {
    const { result } = renderHook(() => usePortCheck(null));

    expect((await result.current.ensure({ from: STRING, to: STRING })).ok).toBe(false);
  });
});
