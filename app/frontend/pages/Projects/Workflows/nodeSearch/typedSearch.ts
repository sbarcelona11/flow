import type { ModuleBlock } from '@/types/generated';

import { blockOutFile } from '../canvas/connections';
import type { PortPair, Verdict } from '../canvas/usePortCheck';
import { isCompositeBlock } from '../useBlocks';

import type { LibraryEntry } from './nodeLibrary';

/** Where the drag started: the port's side as seen on its own node, and what `pairsFrom` knows of it. */
export interface TypedOrigin {
  /** A step id, a group node id, or START_NODE_ID. */
  nodeId: string;
  /** `out:<port>`, `in:<port>`, `out:ctx:<key>`, or `out` for an agent with one declared file. */
  handleId: string;
  side: 'out' | 'in';
  type: string | null;
  /** Out side: the file the port is read from. */
  file?: string;
  /** Out side: the step that writes `file`; none for a Start output. */
  producer?: number;
  /** In side: a group input that is an argument's whole value. */
  wholeArgument?: boolean;
  fromStart: boolean;
}

export interface PortFit {
  entryId: string;
  port: string;
  type: string;
  pair: PortPair;
}

export interface TypedOffer {
  entry: LibraryEntry;
  port: string;
  type: string;
  note: string | null;
  checked: boolean;
}

const isComposite = (entry: LibraryEntry, block: ModuleBlock | undefined) => {
  if (entry.pick.kind === 'install') return entry.pick.entry.executor === 'composite';
  return entry.origin === 'builtin' || (block !== undefined && isCompositeBlock(block));
};

const outFile = (block: ModuleBlock | undefined, composite: boolean, port: string) => {
  if (!block) return undefined;
  return composite ? block.composite?.ports.out[port]?.output : blockOutFile(block, port);
};

/** Each port of each block entry a drag from `origin` could be dropped on once the block is inserted, as a pair to check. */
export function candidatePairs(entries: LibraryEntry[], origin: TypedOrigin, blocks: ModuleBlock[]): PortFit[] {
  const byKey = new Map(blocks.map((block) => [block.key, block]));
  return entries.flatMap<PortFit>((entry) => {
    const { pick } = entry;
    if (pick.kind !== 'block' && pick.kind !== 'install') return [];
    const block = pick.kind === 'block' ? byKey.get(pick.key) : undefined;
    const composite = isComposite(entry, block);
    if (origin.fromStart && !composite) return [];
    if (origin.side === 'out') {
      if (!composite && block?.target?.type === 'wrapper') return [];
      return Object.entries(entry.inPorts).map(([port, type]) => ({
        entryId: entry.id,
        port,
        type,
        pair: {
          from: origin.type,
          to: type,
          ...(origin.file ? { file: origin.file } : {}),
          ...(composite && block?.composite?.ports.in[port]?.wholeArgument ? { jsonArgument: true } : {}),
        },
      }));
    }
    return Object.entries(entry.outPorts).map(([port, type]) => {
      const file = outFile(block, composite, port);
      return {
        entryId: entry.id,
        port,
        type,
        pair: {
          from: type,
          to: origin.type,
          ...(file ? { file } : {}),
          ...(origin.wholeArgument ? { jsonArgument: true } : {}),
        },
      };
    });
  });
}

/** Offers from the verdicts; `undefined` verdicts are kept as unchecked only when `failed` is true. */
export function typedOffers(
  fits: PortFit[],
  entries: LibraryEntry[],
  verdict: (pair: PortPair) => Verdict | undefined,
  failed: boolean,
): TypedOffer[] {
  return entries.flatMap((entry) =>
    fits
      .filter((fit) => fit.entryId === entry.id)
      .flatMap<TypedOffer>((fit) => {
        const answer = verdict(fit.pair);
        const base = { entry, port: fit.port, type: fit.type };
        if (answer) return answer.ok ? [{ ...base, note: answer.note, checked: true }] : [];
        return failed ? [{ ...base, note: null, checked: false }] : [];
      }),
  );
}
