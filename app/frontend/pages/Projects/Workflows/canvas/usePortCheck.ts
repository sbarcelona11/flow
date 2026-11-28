import { useMemo } from 'react';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { portCheckApiV1ProjectBlocksPath } from 'shared/routes';

export interface PortPair {
  from: string | null;
  to: string | null;
  file?: string;
  /** The input is the whole value of an inner action argument: the server reads a `.json` output as data there, as Save does. */
  jsonArgument?: boolean;
}

export interface Verdict {
  ok: boolean;
  reason: string | null;
  note: string | null;
}

export interface PortCheck {
  /** The cached answer, or undefined while none has arrived. */
  verdict: (pair: PortPair) => Verdict | undefined;
  /** Asks for every pair not known yet, in one request. */
  prefetch: (pairs: PortPair[]) => void;
  ensure: (pair: PortPair) => Promise<Verdict>;
}

const failure = (reason: string): Verdict => ({ ok: false, reason, note: null });
const UNREACHABLE = failure('The type check could not be reached. Try again.');
const BUSY = failure('The type check is busy. Try again in a moment.');
const failureOf = (error: unknown) => (error instanceof ApiError && error.status === 429 ? BUSY : UNREACHABLE);
/** The server's most pairs per request. */
const BATCH = 50;

const normal = (pair: PortPair): PortPair => ({
  from: pair.from,
  to: pair.to,
  ...(pair.file ? { file: pair.file } : {}),
  ...(pair.jsonArgument ? { jsonArgument: true } : {}),
});
const keyOf = (pair: PortPair) => JSON.stringify(normal(pair));
const wire = ({ jsonArgument, ...pair }: PortPair) => ({ ...pair, ...(jsonArgument ? { json_argument: true } : {}) });

/**
 * The server's answers on whether an output type fits an input type, cached per pair for the life of the component.
 * Nothing here decides: a pair with no answer yet is simply unknown.
 */
export function usePortCheck(projectId: number | null): PortCheck {
  return useMemo<PortCheck>(() => {
    const cache = { current: new Map<string, Verdict>() };
    const pending = { current: new Map<string, Promise<Verdict>>() };
    const request = (pairs: PortPair[]) => {
      const fresh = pairs.filter((pair, i) => {
        const key = keyOf(pair);
        return !cache.current.has(key) && !pending.current.has(key) && pairs.findIndex((p) => keyOf(p) === key) === i;
      });
      for (let start = 0; start < fresh.length; start += BATCH) {
        const batch = fresh.slice(start, start + BATCH).map(normal);
        const answered =
          projectId == null
            ? Promise.reject(new Error('no project'))
            : apiRequest<{ verdicts: Verdict[] }>(portCheckApiV1ProjectBlocksPath(projectId), {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ pairs: batch.map(wire) }),
              });
        batch.forEach((pair, index) => {
          const key = keyOf(pair);
          const settled = answered.then(({ verdicts }) => {
            const verdict = verdicts[index];
            if (!verdict) return UNREACHABLE;
            cache.current.set(key, verdict);
            return verdict;
          }, failureOf);
          pending.current.set(key, settled);
          void settled.finally(() => pending.current.delete(key));
        });
      }
    };

    return {
      verdict: (pair) => cache.current.get(keyOf(pair)),
      prefetch: request,
      ensure: (pair) => {
        const key = keyOf(pair);
        const known = cache.current.get(key);
        if (known) return Promise.resolve(known);
        if (!pending.current.has(key)) request([pair]);
        return pending.current.get(key) as Promise<Verdict>;
      },
    };
  }, [projectId]);
}
