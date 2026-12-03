import type { CompanyBlock, ModuleBlock, Step } from '@/types/generated';

import { draftDataStep, draftStep, newForEachStep } from '../builderDraft';
import { isActionBlock, isCompositeBlock } from '../useBlocks';

import type { LibraryEntry } from './nodeLibrary';

type Status = 'idle' | 'loading' | 'ready' | 'error';

export type PickRoute =
  | { route: 'draft'; make: (current: Step[], at: { x: number; y: number } | null) => Step }
  | { route: 'block'; block: ModuleBlock }
  | { route: 'install'; entry: CompanyBlock }
  | { route: 'refused'; message: string };

interface BlockLookup {
  find: (key: string) => ModuleBlock | undefined;
  status: Status;
  aixleStatus: Status;
}

/** Why a block cannot be added, or null when it can: only an available action or composite block makes steps. */
export function blockRefusal(block: ModuleBlock): string | null {
  if (!block.available) return `${block.label} was not added: ${block.unavailableReason ?? 'it is not available'}`;
  if (isCompositeBlock(block) || isActionBlock(block)) return null;
  return `${block.label} was not added: it cannot be added to a workflow`;
}

/** Which existing insertion path a picked library entry takes. */
export function routePick(entry: LibraryEntry, blocks: BlockLookup): PickRoute {
  const { pick } = entry;
  if (pick.kind === 'step') return { route: 'draft', make: (current, at) => draftStep(current, '', pick.step, at) };
  if (pick.kind === 'data') return { route: 'draft', make: (current, at) => draftDataStep(current, pick.target, at) };
  if (pick.kind === 'for_each') return { route: 'draft', make: (current, at) => newForEachStep(current, at) };
  if (pick.kind === 'install') return { route: 'install', entry: pick.entry };

  const block = blocks.find(pick.key);
  if (block) {
    const refusal = blockRefusal(block);
    return refusal ? { route: 'refused', message: refusal } : { route: 'block', block };
  }
  const builtin = entry.origin === 'builtin';
  const failed = (builtin ? blocks.aixleStatus : blocks.status) === 'error';
  return {
    route: 'refused',
    message: failed
      ? `${entry.name} was not added: the ${builtin ? 'Aixle blocks' : 'blocks'} could not be loaded`
      : `${entry.name} was not added: the block is still loading`,
  };
}
