import { act, renderHook } from '@testing-library/react';
import { describe, expect, it } from 'vitest';

import { answerFetch, jsonResponse } from 'test/fetchStub';

import { usePortCheck } from './usePortCheck';

const ROUTE = 'POST /api/v1/projects/1/blocks/port_check';
const STRING = 'aixle/string@1';
const NUMBER = 'aixle/number@1';

describe('usePortCheck', () => {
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

  it('asks nothing without a project', async () => {
    const { result } = renderHook(() => usePortCheck(null));

    expect((await result.current.ensure({ from: STRING, to: STRING })).ok).toBe(false);
  });
});
