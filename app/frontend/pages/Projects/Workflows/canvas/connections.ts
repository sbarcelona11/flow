import type { ModuleBlock, Step } from '@/types/generated';

import { MAX_OUTPUT_TOKENS, type PortBinding, withoutPortBinding, withPortBinding } from '../actionArguments';
import { isCondition, withDependency } from '../builderDraft';
import { blockLabel, instanceOfNode, membersOf } from '../composites';
import type { TypedOrigin } from '../nodeSearch/typedSearch';
import { isLegacyInstance } from '../portBindings';

import { type Branch, branchOf, START_NODE_ID } from './graph';
import type { PortPair } from './usePortCheck';
import type { StartOutput } from './useStartOutputs';

export type Refusal = 'self' | 'exists' | 'cycle';

/** Why `stepId` cannot run after `dependencyId`: the structural rules only, never type or governance rules. */
export function dependencyRefusal(steps: Step[], stepId: number, dependencyId: number): Refusal | null {
  if (stepId === dependencyId) return 'self';
  if (steps.find((s) => s.id === stepId)?.dependsOnStepIds.includes(dependencyId)) return 'exists';
  return withDependency(steps, stepId, dependencyId) ? null : 'cycle';
}

/** The steps `stepId` could be made to run after. */
export function eligibleDependencies(steps: Step[], stepId: number): Step[] {
  return steps.filter((s) => dependencyRefusal(steps, stepId, s.id) === null);
}

export function refusalMessage(refusal: Refusal, stepName: string, dependencyName: string): string {
  if (refusal === 'self') return `${stepName} cannot run after itself`;
  if (refusal === 'exists') return `${stepName} already runs after ${dependencyName}`;
  return `${stepName} cannot run after ${dependencyName}: that would make the workflow loop back on itself`;
}

export type HandleType = 'source' | 'target';

export interface Drop {
  /** The handle the drag started on: `source` is an out handle, `target` an in handle. */
  fromType: HandleType;
  toType: HandleType;
  fromId: number;
  toId: number;
}

/** Who runs after whom in a drop; none when both ends are the same kind of handle. */
export function orientDrop({ fromType, toType, fromId, toId }: Drop): { stepId: number; dependencyId: number } | null {
  if (fromType === toType) return null;
  return fromType === 'source' ? { stepId: toId, dependencyId: fromId } : { stepId: fromId, dependencyId: toId };
}

/** Why a drop React Flow refused did nothing; null when the drop is acceptable. */
export function dropMessage(steps: Step[], drop: Drop): string | null {
  const oriented = orientDrop(drop);
  if (!oriented) return 'Connect a step’s out handle to another step’s in handle';
  const refusal = dependencyRefusal(steps, oriented.stepId, oriented.dependencyId);
  if (!refusal) return null;
  const name = (id: number) => steps.find((s) => s.id === id)?.name ?? 'A step';
  return refusalMessage(refusal, name(oriented.stepId), name(oriented.dependencyId));
}

/** The file a block's out port is saved as: the name the server gives the block, `<port>.json` for any other port. */
export const blockOutFile = (block: ModuleBlock, port: string) =>
  port === Object.keys(block.ports.out ?? {})[0] ? (block.outputFile ?? `${port}.json`) : `${port}.json`;

export interface BindingOption {
  stepId: number;
  stepName: string;
  port: string;
  /** The declared port type, shown as text; never compared with the argument's. */
  type: string | null;
  /** The output file the port is saved as. */
  file?: string;
}

/** Every out port, that the step declares as an output file, of a step `targetId` could run after. */
export function bindingOptions(steps: Step[], blocks: ModuleBlock[], targetId: number | null): BindingOption[] {
  const byKey = new Map(blocks.map((b) => [b.key, b]));
  return steps.flatMap((source) => {
    const refusal = targetId === null ? null : dependencyRefusal(steps, targetId, source.id);
    if (refusal !== null && refusal !== 'exists') return [];
    const declared = new Set(source.outputAssetSpecs.map((spec) => spec.name));
    const key = source.kind === 'action' ? source.kindConfig.block : undefined;
    const block = key ? byKey.get(key) : undefined;
    const own: BindingOption[] = Object.entries(block?.ports.out ?? {})
      .filter(([port]) => block && declared.has(blockOutFile(block, port)))
      .map(([port, type]) => ({
        stepId: source.id,
        stepName: source.name,
        port,
        type: type ?? null,
        file: block ? blockOutFile(block, port) : `${port}.json`,
      }));
    // A step that came from a composite block is also offered under the block's own out port for it.
    const group = source.composite ? byKey.get(source.composite.ref)?.composite : null;
    const exposed: BindingOption[] = Object.entries(group?.ports.out ?? {})
      .filter(([, port]) => port.step === source.composite?.node && declared.has(port.output))
      .filter(([, port]) => !own.some((o) => o.file === port.output))
      .map(([port, { type, output }]) => ({
        stepId: source.id,
        stepName: source.name,
        port,
        type,
        file: output,
      }));
    return [...own, ...exposed];
  });
}

/** The steps of `instance` that take `port` as an argument's whole value, as the block's manifest names them. */
function portTargets(steps: Step[], blocks: ModuleBlock[], instance: string, port: string) {
  const members = steps.filter((s) => s.composite?.instance === instance);
  const targets = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite?.ports.in[port]?.targets ?? [];
  return targets.flatMap(({ node, argument }) => {
    const step = members.find((s) => s.composite?.node === node);
    return step ? [{ stepId: step.id, argument }] : [];
  });
}

/** The step that takes the group's in port, whose "Bind to…" options apply to it; null when the port cannot be bound. */
export const groupPortTargetStepId = (steps: Step[], blocks: ModuleBlock[], instance: string, port: string) =>
  portTargets(steps, blocks, instance, port)[0]?.stepId ?? null;

/** Whether an in port of a group can be bound after insertion: its manifest names an argument to write to. */
export const groupPortBindable = (steps: Step[], blocks: ModuleBlock[], instance: string, port: string) =>
  portTargets(steps, blocks, instance, port).length > 0;

/**
 * The steps with the argument(s) the block names for `port` fed by `option`'s output, and each of those steps running
 * after its producer. All or nothing: `null` when there is nothing to write to or any one binding is refused.
 */
export function withGroupPortBinding(
  steps: Step[],
  blocks: ModuleBlock[],
  instance: string,
  port: string,
  option: BindingOption,
): Step[] | null {
  const targets = portTargets(steps, blocks, instance, port);
  if (targets.length === 0) return null;
  let result: Step[] | null = steps;
  for (const { stepId, argument } of targets) {
    result =
      result &&
      withPortBinding(result, { from: option.stepId, port: option.port, file: option.file, to: stepId, argument });
  }
  return result;
}

/** The steps with the arguments of `port` cleared; the dependencies stay. */
export function withoutGroupPortBinding(steps: Step[], blocks: ModuleBlock[], instance: string, port: string): Step[] {
  return portTargets(steps, blocks, instance, port).reduce(
    (acc, { stepId, argument }) => withoutPortBinding(acc, stepId, argument),
    steps,
  );
}

/** Why a binding `withPortBinding` refused did nothing. */
export function bindingRefusalMessage(steps: Step[], { from, to }: PortBinding): string {
  const name = (id: number) => steps.find((s) => s.id === id)?.name ?? 'A step';
  const target = steps.find((s) => s.id === to);
  if (target?.kindConfig.target === 'wrapper') return `${name(to)} is a Wrapper action and cannot read step outputs`;
  const refusal = dependencyRefusal(steps, to, from);
  if (refusal && refusal !== 'exists') return refusalMessage(refusal, name(to), name(from));
  return `${name(to)} already reads ${MAX_OUTPUT_TOKENS} step outputs, the most one action can`;
}

export const PORT_HANDLE = /^(in|out):(.+)$/;
export const NOT_PORTS = 'Connect an output port to an input port';
const START_TO_GROUPS = 'The start outputs connect to the inputs of a block group';

/** One end of a port connection: the port's name and declared type, and the step or instance it belongs to. */
interface PortEnd {
  name: string;
  type: string | null;
  /** The file an out port is read from. */
  file: string;
  /** The step an out port is produced by, or the action step an in port belongs to. */
  step: Step | null;
  /** The block instance of a group's port; null for a step's own. */
  instance: string | null;
  /** An in port that is the whole value of an inner action argument; the type check reads a `.json` output as data there. */
  wholeArgument?: boolean;
  /** Where the end can be connected: false for a legacy instance, whose inputs were fixed when inserted. */
  open: boolean;
}

/** The handle of one Start output; the key is what a `context` binding stores. */
export const START_HANDLE = /^out:ctx:(.+)$/;

function portEnd(
  steps: Step[],
  blocks: ModuleBlock[],
  nodeId: string,
  handle: string | null | undefined,
  startOutputs: StartOutput[] = [],
): PortEnd | null {
  if (nodeId === START_NODE_ID) {
    const key = handle ? START_HANDLE.exec(handle)?.[1] : undefined;
    const output = startOutputs.find((o) => o.key === key);
    return output ? { name: output.key, type: output.type, file: '', step: null, instance: null, open: true } : null;
  }
  const side = handle ? PORT_HANDLE.exec(handle) : null;
  if (!side) return handle === 'out' ? agentEnd(steps, nodeId) : null;
  const [, direction, name] = side;
  const instance = instanceOfNode(nodeId);
  if (instance !== null) {
    const members = membersOf(steps, instance);
    const composite = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite;
    const open = members.length > 0 && !isLegacyInstance(members);
    if (direction === 'out') {
      const out = composite?.ports.out[name];
      const producer = out && members.find((m) => m.composite?.node === out.step);
      return out && producer ? { name, type: out.type, file: out.output, step: producer, instance, open } : null;
    }
    const input = composite?.ports.in[name];
    return input
      ? { name, type: input.type, file: '', step: null, instance, open, wholeArgument: input.wholeArgument }
      : null;
  }
  const step = steps.find((s) => String(s.id) === nodeId);
  const block =
    step?.kind === 'action' && step.kindConfig.block ? blocks.find((b) => b.key === step.kindConfig.block) : undefined;
  const ports = direction === 'out' ? block?.ports.out : block?.ports.in;
  if (!step || !block || !ports || !(name in ports)) return null;
  const open = direction === 'out' || step.kindConfig.target !== 'wrapper';
  return {
    name,
    type: ports[name] ?? null,
    file: direction === 'out' ? blockOutFile(block, name) : `${name}.json`,
    step,
    instance: null,
    open,
  };
}

/** What a drag from this handle offers the typed search; null for a handle that is no port or cannot be connected. */
export function typedOrigin(
  steps: Step[],
  blocks: ModuleBlock[],
  nodeId: string,
  handleId: string | null | undefined,
  handleType: HandleType,
  startOutputs: StartOutput[] = [],
): TypedOrigin | null {
  const side = handleType === 'source' ? 'out' : 'in';
  if (!handleId || handleId.startsWith('in:') !== (side === 'in')) return null;
  const end = portEnd(steps, blocks, nodeId, handleId, startOutputs);
  if (!end || (side === 'in' && !end.open)) return null;
  return {
    nodeId,
    handleId,
    side,
    type: end.type,
    ...(side === 'out' && end.file ? { file: end.file } : {}),
    ...(side === 'out' && end.step ? { producer: end.step.id } : {}),
    ...(side === 'in' && end.wholeArgument ? { wholeArgument: true } : {}),
    fromStart: nodeId === START_NODE_ID,
  };
}

const TEXT_FILE = /\.(md|txt)$/i;
const STRING_TYPE = 'aixle/string@1';
const FILE_TYPE = 'aixle/file@1';

/** The type an agent's declared output file is offered as: text for .md/.txt, a file otherwise. */
export const agentFileType = (name: string) => (TEXT_FILE.test(name) ? STRING_TYPE : FILE_TYPE);

/** The files a step that is not an action writes and a block input could read: its named output specs. */
const declaredFiles = (step: Step) =>
  step.kind === 'agent' ? step.outputAssetSpecs.filter((spec) => !spec.namePattern && spec.name) : [];

/** A plain agent step's `out` handle stands for its one declared output file; with none or several it is no port. */
function agentEnd(steps: Step[], nodeId: string): PortEnd | null {
  const step = steps.find((s) => String(s.id) === nodeId);
  const files = step ? declaredFiles(step) : [];
  if (!step || files.length !== 1) return null;
  const { name } = files[0];
  return { name, type: agentFileType(name), file: name, step, instance: null, open: true };
}

export type ConnectionPlan =
  | { kind: 'dependency'; stepId: number; dependencyId: number }
  | { kind: 'branch'; stepId: number; conditionId: number; branch: Branch }
  | {
      kind: 'group';
      instance: string;
      port: string;
      label: string;
      source: { step: number; file: string };
      sourceName: string;
      sourcePort: string;
      pair: PortPair;
    }
  | {
      kind: 'context';
      instance: string;
      port: string;
      label: string;
      /** The key a `context` binding stores. */
      key: string;
      sourceName: string;
      /** What the Start output is called to a person. */
      sourcePort: string;
      pair: PortPair;
    }
  | { kind: 'action'; binding: PortBinding; sourceName: string; label: string; pair: PortPair }
  | { kind: 'refused'; message: string };

export type GroupPlan = Extract<ConnectionPlan, { kind: 'group' }>;
export type ContextPlan = Extract<ConnectionPlan, { kind: 'context' }>;

interface Linked {
  source: string;
  target: string;
  sourceHandle?: string | null;
  targetHandle?: string | null;
}

const BRANCH_HANDLE = /^branch:(then|else)$/;

/** Why `stepId` cannot run on `branch` of `conditionId`: the dependency rules, plus a repeat of the same branch. */
export function branchRefusal(steps: Step[], stepId: number, conditionId: number, branch: Branch): Refusal | null {
  const step = steps.find((s) => s.id === stepId);
  if (step?.dependsOnStepIds.includes(conditionId)) return branchOf(step, conditionId) === branch ? 'exists' : null;
  return dependencyRefusal(steps, stepId, conditionId);
}

const plain = (handle: string | null | undefined) => handle == null || handle === 'in' || handle === 'out';

/**
 * What a drop from an out handle to an in handle asks for. Port handles are wired by one path whatever their node:
 * the pair of types goes to the server, and only the way the result is written differs between a block instance and an
 * action step. Structural rules (loops) are checked here, type rules are not.
 */
export function planConnection(
  steps: Step[],
  blocks: ModuleBlock[],
  link: Linked,
  startOutputs: StartOutput[] = [],
): ConnectionPlan {
  const branch = link.sourceHandle ? BRANCH_HANDLE.exec(link.sourceHandle)?.[1] : undefined;
  if (branch) {
    const condition = steps.find((s) => String(s.id) === link.source);
    if (!plain(link.targetHandle) || !isCondition(condition) || instanceOfNode(link.target) !== null)
      return { kind: 'refused', message: 'Connect a Condition’s then or else handle to another step’s in handle' };
    return { kind: 'branch', stepId: Number(link.target), conditionId: Number(link.source), branch: branch as Branch };
  }
  if (plain(link.sourceHandle) && plain(link.targetHandle)) {
    const stepId = Number(link.target);
    const dependencyId = Number(link.source);
    if (instanceOfNode(link.source) !== null || instanceOfNode(link.target) !== null)
      return { kind: 'refused', message: NOT_PORTS };
    return { kind: 'dependency', stepId, dependencyId };
  }
  const from = portEnd(steps, blocks, link.source, link.sourceHandle, startOutputs);
  const to = portEnd(steps, blocks, link.target, link.targetHandle, startOutputs);
  const agent = link.sourceHandle === 'out' ? steps.find((s) => String(s.id) === link.source) : undefined;
  if (!from && agent && link.targetHandle?.startsWith('in:') && to)
    return {
      kind: 'refused',
      message:
        declaredFiles(agent).length > 1
          ? "Choose the file from the input's Bind to… menu"
          : 'This step declares no output file to connect',
    };
  const fromPort = link.sourceHandle?.startsWith('out:') || link.sourceHandle === 'out';
  if (!from || !to || !fromPort || !link.targetHandle?.startsWith('in:'))
    return { kind: 'refused', message: NOT_PORTS };
  if (!to.open) return { kind: 'refused', message: 'Inputs fixed when inserted: this block cannot be re-wired' };
  const pair: PortPair = {
    from: from.type,
    to: to.type,
    ...(from.file ? { file: from.file } : {}),
    ...(to.wholeArgument ? { jsonArgument: true } : {}),
  };
  const members = to.instance === null ? [] : membersOf(steps, to.instance);
  const label = blockLabel(members[0]?.composite?.ref ?? '', blocks);
  if (link.source === START_NODE_ID) {
    if (to.instance === null) return { kind: 'refused', message: START_TO_GROUPS };
    const output = startOutputs.find((o) => o.key === from.name) as StartOutput;
    return {
      kind: 'context',
      instance: to.instance,
      port: to.name,
      label,
      key: from.name,
      sourceName: 'Start',
      sourcePort: output.label,
      pair,
    };
  }
  const producer = from.step as Step;
  if (to.instance !== null) {
    if (from.instance === to.instance) return { kind: 'refused', message: `${label} cannot read its own output` };
    return {
      kind: 'group',
      instance: to.instance,
      port: to.name,
      label,
      source: { step: producer.id, file: from.file },
      sourceName: producer.name,
      sourcePort: from.name,
      pair,
    };
  }
  const target = to.step as Step;
  return {
    kind: 'action',
    binding: {
      from: producer.id,
      port: from.name,
      file: from.file,
      to: target.id,
      argument: to.name,
    },
    sourceName: producer.name,
    label: target.name,
    pair,
  };
}

/** Whether a handle is a port's rather than a step's plain in/out. */
export const isPortHandle = (handle: string | null | undefined) => handle != null && PORT_HANDLE.test(handle);

/** The pairs a drag from this handle could end in, for the one request made when the drag starts. */
export function pairsFrom(
  steps: Step[],
  blocks: ModuleBlock[],
  start: { nodeId: string; handleId: string | null | undefined; type: HandleType },
  startOutputs: StartOutput[] = [],
): PortPair[] {
  const ends = (direction: 'in' | 'out') => {
    const found: { type: string | null; file: string; whole?: boolean }[] = [];
    const groupNodes = new Set(steps.flatMap((s) => (s.composite ? [s.composite.instance] : [])));
    const names = (type: string | null, file: string, whole = false) => found.push({ type, file, whole });
    for (const instance of groupNodes) {
      const members = membersOf(steps, instance);
      const composite = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite;
      if (!composite || isLegacyInstance(members)) continue;
      if (direction === 'in') Object.values(composite.ports.in).forEach((p) => names(p.type, '', p.wholeArgument));
      else Object.values(composite.ports.out).forEach((p) => names(p.type, p.output));
    }
    if (direction === 'out') startOutputs.forEach((o) => names(o.type, ''));
    for (const step of steps) {
      const block =
        step.kind === 'action' && step.kindConfig.block
          ? blocks.find((b) => b.key === step.kindConfig.block)
          : undefined;
      if (!block) continue;
      if (direction === 'in' && step.kindConfig.target !== 'wrapper')
        Object.values(block.ports.in ?? {}).forEach((type) => names(type ?? null, ''));
      if (direction === 'out')
        Object.entries(block.ports.out ?? {}).forEach(([port, type]) => names(type ?? null, blockOutFile(block, port)));
    }
    return found;
  };
  const known = portEnd(steps, blocks, start.nodeId, start.handleId, startOutputs);
  if (!known) return [];
  if (start.type === 'source')
    return ends('in').map((to) => ({
      from: known.type,
      to: to.type,
      ...(known.file ? { file: known.file } : {}),
      ...(to.whole ? { jsonArgument: true } : {}),
    }));
  return ends('out').map((from) => ({
    from: from.type,
    to: known.type,
    ...(from.file ? { file: from.file } : {}),
    ...(known.wholeArgument ? { jsonArgument: true } : {}),
  }));
}

/** The files plain agent steps declare as outputs, offered as sources the way a block's out ports are. */
export const agentFileOptions = (steps: Step[]): BindingOption[] =>
  steps.flatMap((step) =>
    declaredFiles(step).map((spec) => ({
      stepId: step.id,
      stepName: step.name,
      port: spec.name,
      type: agentFileType(spec.name),
      file: spec.name,
    })),
  );

/**
 * The out ports an in port of a stored instance could be fed from: those of steps outside it that none of the port's
 * consumers would loop back through.
 */
export function storedBindingOptions(
  steps: Step[],
  blocks: ModuleBlock[],
  instance: string,
  port: string,
): BindingOption[] {
  const members = membersOf(steps, instance);
  const nodes = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite?.ports.in[port]?.consumers ?? [];
  const consumers = members.filter((m) => m.composite && nodes.includes(m.composite.node));
  const own = new Set(members.map((m) => m.id));
  return [...bindingOptions(steps, blocks, null), ...agentFileOptions(steps)].filter(
    (option) =>
      !own.has(option.stepId) &&
      consumers.every((c) => {
        const refusal = dependencyRefusal(steps, c.id, option.stepId);
        return refusal === null || refusal === 'exists';
      }),
  );
}

/** The plan a "Bind to…" choice stands for: the same one a drag onto the in port makes. */
export function planStoredBinding(
  steps: Step[],
  blocks: ModuleBlock[],
  instance: string,
  port: string,
  option: BindingOption,
): GroupPlan | null {
  const members = membersOf(steps, instance);
  const input = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite?.ports.in[port];
  const producer = steps.find((s) => s.id === option.stepId);
  if (!input || !producer || isLegacyInstance(members)) return null;
  const file = option.file ?? `${option.port}.json`;
  return {
    kind: 'group',
    instance,
    port,
    label: blockLabel(members[0]?.composite?.ref ?? '', blocks),
    source: { step: producer.id, file },
    sourceName: option.stepName,
    sourcePort: option.port,
    pair: { from: option.type, to: input.type, file },
  };
}

/** The plan a "Bind to…" choice of a Start output stands for: the same one a drag from its handle onto the port makes. */
export function planStartBinding(
  steps: Step[],
  blocks: ModuleBlock[],
  instance: string,
  port: string,
  output: StartOutput,
): ContextPlan | null {
  const members = membersOf(steps, instance);
  const input = blocks.find((b) => b.key === members[0]?.composite?.ref)?.composite?.ports.in[port];
  if (!input || isLegacyInstance(members)) return null;
  return {
    kind: 'context',
    instance,
    port,
    label: blockLabel(members[0]?.composite?.ref ?? '', blocks),
    key: output.key,
    sourceName: 'Start',
    sourcePort: output.label,
    pair: { from: output.type, to: input.type },
  };
}
