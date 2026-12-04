import { useCallback, useEffect, useMemo, useState } from 'react';

import type { ModuleBlock } from '@/types/generated';

import type { LibraryEntry } from '../nodeSearch/nodeLibrary';
import {
  candidatePairs,
  type PortFit,
  type TypedOffer,
  type TypedOrigin,
  typedOffers,
} from '../nodeSearch/typedSearch';

import type { PortCheck, PortPair } from './usePortCheck';

export type TypedStatus = 'checking' | 'ready' | 'failed';

export interface TypedResult {
  status: TypedStatus;
  offers: TypedOffer[];
  /** The pair the offer of `entryId` at `port` was checked as. */
  pairOf: (entryId: string, port: string) => PortPair | undefined;
}

const NO_OFFERS: TypedOffer[] = [];

/**
 * The nodes that fit a dragged port, as the server judges them: every candidate pair is asked for in one batch, and
 * the status turns from checking to ready, or to failed when some pair got no answer.
 */
export function useTypedSearch(
  origin: TypedOrigin | null,
  entries: LibraryEntry[],
  blocks: ModuleBlock[],
  portCheck: PortCheck,
): TypedResult | null {
  const fits = useMemo(() => (origin ? candidatePairs(entries, origin, blocks) : null), [origin, entries, blocks]);
  const [checked, setChecked] = useState<{ fits: PortFit[]; failed: boolean } | null>(null);

  useEffect(() => {
    if (!fits) return;
    let current = true;
    const pairs = fits.map((fit) => fit.pair);
    portCheck.prefetch(pairs);
    void Promise.all(pairs.map((pair) => portCheck.ensure(pair))).then(() => {
      if (current) setChecked({ fits, failed: pairs.some((pair) => !portCheck.verdict(pair)) });
    });
    return () => {
      current = false;
    };
  }, [fits, portCheck]);

  const done = fits !== null && checked?.fits === fits ? checked : null;
  const offers = useMemo(
    () => (fits && done ? typedOffers(fits, entries, portCheck.verdict, done.failed) : NO_OFFERS),
    [fits, done, entries, portCheck],
  );
  const pairOf = useCallback(
    (entryId: string, port: string) => fits?.find((fit) => fit.entryId === entryId && fit.port === port)?.pair,
    [fits],
  );

  if (!fits) return null;
  return { status: done ? (done.failed ? 'failed' : 'ready') : 'checking', offers, pairOf };
}
