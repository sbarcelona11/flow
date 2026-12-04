import type { ModuleBlock, Step } from '@/types/generated';

import {
  isDraftId,
  outputTokens,
  revisingApprovalOf,
  stepKey,
  withDependency,
  withoutDependency,
} from './builderDraft';
import { groupNodeId, instancesOf, membersOf } from './composites';

export type PortSource = NonNullable<Step['portBindings']>[string];

/** The server caps a typed value at 4 KB of bytes, not characters. */
const LITERAL_MAX_BYTES = 4096;
const encoder = new TextEncoder();

export const overLiteralCap = (value: unknown): boolean =>
  typeof value === 'string' && encoder.encode(value).length > LITERAL_MAX_BYTES;

export function clipToBytes(value: string): string {
  if (!overLiteralCap(value)) return value;
  let clipped = '';
  let used = 0;
  for (const char of value) {
    used += encoder.encode(char).length;
    if (used > LITERAL_MAX_BYTES) break;
    clipped += char;
  }
  return clipped;
}

interface SourceOption {
  value: string;
  label: string;
}

/** The option groups of a "where does this input come from" picker: earlier steps' files, then the Start's values. */
export const sourceGroups = (earlier: SourceOption[], start: SourceOption[]) => [
  ...(earlier.length > 0 ? [{ group: 'Earlier steps', items: earlier }] : []),
  ...(start.length > 0 ? [{ group: 'Start', items: start }] : []),
];

/**
 * An instance made before bindings were stored: its text is pasted in, so its ports cannot be re-bound. A step
 * without the field counts the same as one with null, so `bindingsOf` and this agree.
 */
export const isLegacyInstance = (members: Step[]): boolean =>
  members.length > 0 && members.every((s) => s.composite != null && s.portBindings == null);

/** The binding map the instance stores, or null for a legacy one. Every step of an instance carries the same map. */
export const bindingsOf = (members: Step[]): Record<string, PortSource> | null =>
  members.find((s) => s.portBindings != null)?.portBindings ?? null;

/** How a stored `output` source names a producer: a saved step by its id, a step still to be saved by its `new-<n>` key. */
export const producerRef = (id: number): number | string => (isDraftId(id) ? stepKey(id) : id);

export const namesStep = (id: number, ref: number | string) => id === ref || stepKey(id) === String(ref);

/** The node and handle an `output` source is drawn from. */
export function producerHandle(
  steps: Step[],
  blocks: ModuleBlock[],
  expanded: ReadonlySet<string>,
  source: { step: number | string; file: string },
): { node: string; handle: string } | null {
  const producer = steps.find((s) => namesStep(s.id, source.step));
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

type PortMap = Record<string, PortSource>;

const consumersOf = (blocks: ModuleBlock[], members: Step[], port: string): Step[] => {
  const nodes = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite?.ports.in[port]?.consumers ?? [];
  return members.filter((m) => m.composite && nodes.includes(m.composite.node));
};

const producerOf = (steps: Step[], source: PortSource) =>
  source.output ? steps.find((s) => namesStep(s.id, source.output?.step as number | string)) : undefined;

/** What a consumer waits on to read `producer`: its revising approval when it has one, else the producer itself. */
const anchorOf = (steps: Step[], producer: Step) => revisingApprovalOf(steps, producer.id) ?? producer.id;

const withMap = (steps: Step[], instance: string, map: PortMap): Step[] =>
  steps.map((s) => (s.composite?.instance === instance ? { ...s, portBindings: map } : s));

/**
 * The steps with `port` of `instance` bound to `source`: the full map on every step of the instance, and for an
 * `output` source each consumer running after the producer (or its revising approval). `creates_dependency` is true
 * only when every one of those dependencies is new: removing the binding takes the dependency from all consumers, so
 * it must never be set when any of them already had one of its own. A mixed port stores false and leaves the
 * dependencies behind as ordinary, deletable ones. A port that was bound
 * is re-pointed. `null` for a legacy instance, a producer inside the instance, or a dependency that would loop.
 */
export function withStoredBinding(
  steps: Step[],
  blocks: ModuleBlock[],
  instance: string,
  port: string,
  source: PortSource,
): Step[] | null {
  const members = membersOf(steps, instance);
  if (members.length === 0 || isLegacyInstance(members)) return null;
  const previous = bindingsOf(members) ?? {};
  let result = port in previous ? withoutStoredBinding(steps, blocks, instance, port) : steps;
  const entry: PortSource = { ...source };
  delete entry.creates_dependency;
  let created = false;
  let existing = false;

  if (source.output) {
    const producer = producerOf(result, source);
    if (!producer || producer.composite?.instance === instance) return null;
    entry.output = { ...source.output, step: producerRef(producer.id) };
    const anchor = anchorOf(result, producer);
    for (const consumer of consumersOf(blocks, membersOf(result, instance), port)) {
      const current = result.find((s) => s.id === consumer.id) as Step;
      if (current.dependsOnStepIds.includes(anchor)) {
        existing = true;
        continue;
      }
      const ordered = withDependency(result, consumer.id, anchor);
      if (!ordered) return null;
      result = ordered;
      created = true;
    }
  }

  const stored: PortMap = {
    ...(bindingsOf(membersOf(result, instance)) ?? {}),
    [port]: source.output ? { ...entry, creates_dependency: created && !existing } : entry,
  };
  return withMap(result, instance, stored);
}

/** Whether the consumer's own text or arguments name the producer or its anchor, which the server reads as a need. */
function namesProducer(consumer: Step, keys: string[]): boolean {
  const texts = [consumer.instructions, ...consumer.subSteps.map((s) => s.instructions)];
  const named = (text: string | null) =>
    keys.some((key) => (text ?? '').includes(`{{step:${key}}}`) || (text ?? '').includes(`{{output:${key}:`));
  return (
    texts.some(named) || outputTokens(consumer.kindConfig.arguments).some((ref) => keys.includes(ref.stepRef ?? ''))
  );
}

/**
 * The steps with the value typed into a port's field, or that value removed when `text` is `undefined`. Null while
 * the port reads an output or the Start: a field that closes after a binding was made must not replace it.
 */
export function withFieldLiteral(
  steps: Step[],
  blocks: ModuleBlock[],
  instance: string,
  port: string,
  text: string | undefined,
): Step[] | null {
  const current = bindingsOf(membersOf(steps, instance))?.[port];
  if (current && current.literal === undefined) return null;
  if (text !== undefined) return withStoredBinding(steps, blocks, instance, port, { literal: clipToBytes(text) });
  return current ? withoutStoredBinding(steps, blocks, instance, port) : null;
}

/**
 * The steps with `port` removed from every member of the instance. When the source created its dependency, each
 * consumer stops running after the anchor unless another binding of the instance still reads it or the consumer's text
 * names it; a binding that keeps one inherits the flag, so removing that one later cleans up too.
 */
export function withoutStoredBinding(steps: Step[], blocks: ModuleBlock[], instance: string, port: string): Step[] {
  const members = membersOf(steps, instance);
  const map = bindingsOf(members);
  const removed = map?.[port];
  if (!map || !removed) return steps;
  const rest = Object.fromEntries(Object.entries(map).filter(([name]) => name !== port));
  let result = withMap(steps, instance, rest);

  const producer = producerOf(steps, removed);
  if (!producer || removed.creates_dependency !== true) return result;
  const anchor = anchorOf(steps, producer);
  const keys = [stepKey(producer.id), stepKey(anchor)];
  const sameAnchor = Object.entries(rest).filter(([, other]) => {
    const otherProducer = producerOf(steps, other);
    return otherProducer && anchorOf(steps, otherProducer) === anchor;
  });

  const inherit = new Set<string>();
  for (const consumer of consumersOf(blocks, members, port)) {
    const heir = sameAnchor.find(([name]) => consumersOf(blocks, members, name).some((c) => c.id === consumer.id));
    if (heir) {
      inherit.add(heir[0]);
      continue;
    }
    if (namesProducer(consumer, keys)) continue;
    result = withoutDependency(result, consumer.id, anchor);
  }
  if (inherit.size === 0) return result;
  const handed: PortMap = Object.fromEntries(
    Object.entries(rest).map(([name, other]) => [
      name,
      inherit.has(name) ? { ...other, creates_dependency: true } : other,
    ]),
  );
  return withMap(result, instance, handed);
}

/** The steps without any binding that reads `stepId`, and without the dependencies those bindings created. */
export function withoutBindingsTo(steps: Step[], blocks: ModuleBlock[], stepId: number): Step[] {
  let result = steps;
  for (const instance of instancesOf(steps).keys()) {
    const map = bindingsOf(membersOf(result, instance)) ?? {};
    for (const [port, source] of Object.entries(map)) {
      if (source.output && namesStep(stepId, source.output.step))
        result = withoutStoredBinding(result, blocks, instance, port);
    }
  }
  return result;
}

/** The map as the Save request sends it: an `output` step named by its payload key, like `dependsOnStepIds`. */
export function portBindingsPayload(map: PortMap): PortMap {
  return Object.fromEntries(
    Object.entries(map).map(([port, source]) => [
      port,
      source.output
        ? {
            ...source,
            output: {
              ...source.output,
              step: typeof source.output.step === 'number' ? stepKey(source.output.step) : source.output.step,
            },
          }
        : source,
    ]),
  );
}
