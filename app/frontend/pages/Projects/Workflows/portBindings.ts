import type { ModuleBlock, Step } from '@/types/generated';

import { stepKey } from './builderDraft';
import { groupNodeId } from './composites';

export type PortSource = NonNullable<Step['portBindings']>[string];

/**
 * An instance made before bindings were stored: its text is pasted in, so its ports cannot be re-bound. A step
 * without the field counts the same as one with null, so `bindingsOf` and this agree.
 */
export const isLegacyInstance = (members: Step[]): boolean =>
  members.length > 0 && members.every((s) => s.composite != null && s.portBindings == null);

/** The binding map the instance stores, or null for a legacy one. Every step of an instance carries the same map. */
export const bindingsOf = (members: Step[]): Record<string, PortSource> | null =>
  members.find((s) => s.portBindings != null)?.portBindings ?? null;

/** The node and handle an `output` source is drawn from. */
export function producerHandle(
  steps: Step[],
  blocks: ModuleBlock[],
  expanded: ReadonlySet<string>,
  source: { step: number | string; file: string },
): { node: string; handle: string } | null {
  const producer = steps.find((s) => stepKey(s.id) === String(source.step));
  if (!producer) return null;
  const blockOf = (key: string | undefined) => blocks.find((b) => b.key === key);

  const instance = producer.composite?.instance;
  if (instance && !expanded.has(instance)) {
    const out = blockOf(producer.composite?.ref)?.composite?.ports.out ?? {};
    const port = Object.entries(out).find(
      ([, { step, output }]) => step === producer.composite?.node && output === source.file,
    )?.[0];
    return { node: groupNodeId(instance), handle: port ? `out:${port}` : 'out' };
  }

  const port = source.file.replace(/\.json$/, '');
  const block = producer.kind === 'action' ? blockOf(producer.kindConfig.block) : undefined;
  return { node: String(producer.id), handle: block && port in (block.ports.out ?? {}) ? `out:${port}` : 'out' };
}
