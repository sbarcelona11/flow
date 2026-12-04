import type { Edge, Node } from '@xyflow/react';

import type { ModuleBlock, Node as ContractNode, RunnableWorkflow, Step } from '@/types/generated';

import { FOR_EACH_DEFAULT_ITEMS, forEachEstimateLine } from 'shared/lib/forEachEstimate';
import { scanReferences } from 'shared/lib/references';

import { FOR_EACH_NAME, isCondition, isForEach, KIND_LABELS, stepKey } from '../builderDraft';
import { frameNodeId, groupNodeId, type GroupSummary, instancesOf, rerouteEdges, summarizeGroup } from '../composites';
import type { WorkflowIssue } from '../dataFlow';
import { bindingsOf, namesStep, producerHandle } from '../portBindings';

import { LAYER_GAP, NODE_HEIGHT, NODE_WIDTH, resolvePositions, type LayoutStep } from './layout';
import type { LoopBody } from './loopBody';
import { portLook } from './portFamily';
import type { LoopBodyState } from './useLoopBodies';
import type { StartOutput } from './useStartOutputs';
import classes from './WorkflowCanvas.module.css';

export interface PortChip {
  name: string;
  type: string | null;
  invalid: boolean;
}

/** Whether a REST block's app is ready, as the nodes API reports it for this project. */
export type NodeConnection = NonNullable<ContractNode['connection']>;

export interface StepNodeData extends Record<string, unknown> {
  step: Step;
  kindLabel: string;
  problems: WorkflowIssue[];
  ports: { in: PortChip[]; out: PortChip[] } | null;
  /** Null unless the step is a block. `bound`: in ports fed by another step's output. `bindable`: false for a Wrapper target, which cannot read step outputs. */
  binding: { bound: string[]; bindable: boolean } | null;
  blockLabel: string | null;
  connection: NodeConnection | null;
  /** A Run a workflow node's effect: the body's current one when the workflow is loaded, else the one saved with the step. */
  bodyEffect: Step['derivedEffect'];
  /** A For each node's limits and what one run of it is expected to cost, in words; null for any other node. */
  loopLine: string | null;
  /** A saved For each node can show its body; null for any other node. */
  loopToggle: { open: boolean } | null;
}

export type StepNode = Node<StepNodeData, 'step'>;

export interface CompositeNodeData extends Record<string, unknown> {
  instance: string;
  summary: GroupSummary;
  /** An expanded instance is drawn as a frame behind its steps; a collapsed one is a single node. */
  expanded: boolean;
  /** The problems of every inner step, each list with the step it is about. */
  problems: { step: Step; issues: WorkflowIssue[] }[];
}

export type CompositeNode = Node<CompositeNodeData, 'composite'>;

export interface LoopFrameData extends Record<string, unknown> {
  stepId: number;
  loopName: string;
  status: LoopBodyState['status'];
  body: LoopBody | null;
}

/** The read-only body of an expanded For each node, drawn below it. */
export type LoopFrameNode = Node<LoopFrameData, 'loopFrame'>;

/** Where a `context` binding is drawn from: the Start node, one handle per context key. */
export const START_NODE_ID = 'start';

export interface StartNodeOutput {
  key: string;
  type: string | null;
  triggers: string[];
  /** The plain name of the value. */
  title: string;
  /** What assistive tech reads: the name, the type and where it comes from. */
  label: string;
  handle: string;
  /** A key a binding stores that no enabled trigger provides (its trigger was removed). */
  missing?: boolean;
}

export interface StartNodeData extends Record<string, unknown> {
  outputs: StartNodeOutput[];
  /** The outputs could not be loaded, so the node says so instead of listing or hinting. */
  error: boolean;
}

export type StartNode = Node<StartNodeData, 'start'>;
export type CanvasNode = StepNode | CompositeNode | StartNode | LoopFrameNode;

export const COMPOSITE_HEIGHT = 140;
const FRAME_PADDING = 24;
const FRAME_HEAD = 56;

export interface CanvasGraphInput {
  steps: (Step & Pick<LayoutStep, 'canvasPosition'>)[];
  issues: WorkflowIssue[];
  blocks: ModuleBlock[];
  /** The nodes the builder can place; a REST block's node says whether its app is connected. */
  contractNodes?: ContractNode[];
  selectedId: number | null;
  readOnly: boolean;
  /** Instances shown with their steps. The rest of the composite blocks are collapsed to one node. */
  expanded?: ReadonlySet<string>;
  /** What the workflow's triggers provide. Given (even empty), the Start node is drawn and its outputs can be wired. */
  startOutputs?: StartOutput[];
  /** The outputs failed to load: the Start node is drawn with that message and no context edges. */
  startError?: boolean;
  /** The workflows a Run a workflow node can run: the node says which one it runs. */
  runnableWorkflows?: RunnableWorkflow[];
  /** The For each nodes (by step id) whose body is shown. */
  openLoops?: ReadonlySet<number>;
  /** Precomputed `resolvePositions(steps)`, so a caller can memoise the layout on `layoutKey`. */
  positions?: Map<number, { x: number; y: number }>;
}

export type Branch = 'then' | 'else';

/** The branch of `condition` that `step` runs on; null for an ordinary dependency. */
export function branchOf(step: Pick<Step, 'branchDependencies'>, condition: number): Branch | null {
  const found = Object.entries(step.branchDependencies ?? {}).find(([id]) => Number(id) === condition);
  return found ? (found[1] as Branch) : null;
}

const MISMATCH_FIELD = /^arguments\.(.+)$/;
const BINDING_MISMATCH_FIELD = /^bindings\.(.+)$/;

const chipsEqual = (a: PortChip[], b: PortChip[]) =>
  a.length === b.length &&
  a.every((c, i) => c.name === b[i].name && c.type === b[i].type && c.invalid === b[i].invalid);

const sameData = (a: StepNodeData, b: StepNodeData) =>
  (a.binding === null
    ? b.binding === null
    : b.binding !== null &&
      a.binding.bindable === b.binding.bindable &&
      a.binding.bound.join() === b.binding.bound.join()) &&
  a.kindLabel === b.kindLabel &&
  a.blockLabel === b.blockLabel &&
  a.bodyEffect === b.bodyEffect &&
  a.loopLine === b.loopLine &&
  a.loopToggle?.open === b.loopToggle?.open &&
  a.connection?.state === b.connection?.state &&
  a.connection?.connectPath === b.connection?.connectPath &&
  a.connection?.connectorName === b.connection?.connectorName &&
  a.problems.length === b.problems.length &&
  a.problems.every((p, i) => p === b.problems[i]) &&
  (a.ports === null
    ? b.ports === null
    : b.ports !== null && chipsEqual(a.ports.in, b.ports.in) && chipsEqual(a.ports.out, b.ports.out));

// A step that has not changed keeps its `data` object, so a memoised node does not re-render.
const dataCache = new WeakMap<Step, StepNodeData>();

function stableData(step: Step, next: StepNodeData): StepNodeData {
  const cached = dataCache.get(step);
  if (cached && sameData(cached, next)) return cached;
  dataCache.set(step, next);
  return next;
}

function portChips(ports: Record<string, string> | undefined, invalid: Set<string>): PortChip[] {
  return Object.entries(ports ?? {}).map(([name, type]) => ({ name, type: type ?? null, invalid: invalid.has(name) }));
}

const LIST_OF_RECORDS = 'list<record>';

/**
 * A Run a workflow node's out ports are the outputs it collects from its body: shown by name, never connectable. A For
 * each reads a list (its in port, set in its settings) and hands on its items and one list per collected output.
 */
function collectedPorts(step: Step, body: RunnableWorkflow | undefined, invalid: Set<string>): StepNodeData['ports'] {
  const collect = step.kindConfig.collect ?? [];
  if (isForEach(step)) {
    return {
      in: [{ name: 'items', type: 'list', invalid: invalid.has('items') }],
      out: [
        { name: 'items', type: LIST_OF_RECORDS, invalid: false },
        ...collect.map((entry) => ({ name: entry.outputName, type: LIST_OF_RECORDS, invalid: false })),
      ],
    };
  }
  return collect.length === 0
    ? null
    : {
        in: [],
        out: collect.map((entry) => ({
          name: entry.outputName,
          type:
            body?.outputs.find((o) => o.stepKey === entry.stepKey && o.outputName === entry.outputName)?.type ?? null,
          invalid: false,
        })),
      };
}

const runBody = (step: Step, runnable: RunnableWorkflow[]) =>
  step.kind === 'run_workflow' ? runnable.find((workflow) => workflow.id === step.kindConfig.workflowId) : undefined;

function loopLine(step: Step, body: RunnableWorkflow | undefined): string | null {
  const forEach = step.kindConfig.forEach;
  if (!forEach) return null;
  const max = forEach.maxItems ?? FOR_EACH_DEFAULT_ITEMS;
  return body ? forEachEstimateLine(max, body.estimate, 'node') : `Up to ${max} ${max === 1 ? 'item' : 'items'}`;
}

function ariaLabel(step: Step, kindLabel: string, steps: Step[], problems: number): string {
  const after = step.dependsOnStepIds
    .map((id) => steps.find((s) => s.id === id)?.name)
    .filter((name): name is string => Boolean(name));
  const runs = after.length > 0 ? `, runs after ${after.join(', ')}` : '';
  return `${kindLabel} ${step.name}${runs}, ${problems} ${problems === 1 ? 'problem' : 'problems'}`;
}

/** The workflow draft as React Flow nodes and edges: nodes are steps, edges are dependencies and bound block ports. */
export function toCanvasGraph({
  steps,
  issues,
  blocks,
  contractNodes = [],
  selectedId,
  readOnly,
  expanded = new Set<string>(),
  startOutputs,
  startError = false,
  runnableWorkflows = [],
  openLoops = new Set<number>(),
  positions: given,
}: CanvasGraphInput): {
  /** The steps drawn as nodes: all of them, except the ones inside a collapsed instance. */
  nodes: StepNode[];
  /** Frames behind expanded instances and the one node of each collapsed one. */
  groups: CompositeNode[];
  /** The virtual Start node; null when the canvas has no outputs list to draw it from. */
  start: StartNode | null;
  edges: Edge[];
} {
  const blockByKey = new Map(blocks.map((b) => [b.key, b]));
  const blockOf = (step: Step) =>
    step.kind === 'action' && step.kindConfig.block ? blockByKey.get(step.kindConfig.block) : undefined;
  const connectionByBlock = new Map(contractNodes.map((node) => [node.id, node.connection]));
  const stepByKey = new Map(steps.map((s) => [stepKey(s.id), s]));

  const problemsByKey = new Map<string, WorkflowIssue[]>();
  const invalidArgs = new Map<string, Set<string>>();
  const invalidBindings = new Map<string, Set<string>>();
  for (const issue of issues) {
    problemsByKey.set(issue.stepKey, [...(problemsByKey.get(issue.stepKey) ?? []), issue]);
    const arg = issue.code === 'type_mismatch' ? MISMATCH_FIELD.exec(issue.field)?.[1] : undefined;
    if (arg) invalidArgs.set(issue.stepKey, (invalidArgs.get(issue.stepKey) ?? new Set()).add(arg));
    const port =
      issue.code === 'type_mismatch'
        ? (BINDING_MISMATCH_FIELD.exec(issue.field)?.[1] ?? (issue.field === 'for_each.items' ? 'items' : undefined))
        : undefined;
    if (port) invalidBindings.set(issue.stepKey, (invalidBindings.get(issue.stepKey) ?? new Set()).add(port));
  }

  const dataEdges: Edge[] = [];
  const joined = new Set<string>();
  const bound = new Map<string, Set<string>>();
  for (const target of steps) {
    const targetBlock = blockOf(target);
    const args = target.kindConfig.arguments;
    if (!targetBlock || !args) continue;
    for (const [arg, value] of Object.entries(args)) {
      if (typeof value !== 'string' || !(arg in (targetBlock.ports.in ?? {}))) continue;
      const refs = scanReferences(value);
      const ref =
        refs.length === 1 && refs[0].token === value && refs[0].kind === 'output' && refs[0].valid ? refs[0] : null;
      const source = ref?.stepRef ? stepByKey.get(ref.stepRef) : undefined;
      const port = ref?.name?.replace(/\.json$/, '');
      const sourceBlock = source && blockOf(source);
      if (!source || !port || !sourceBlock || !(port in (sourceBlock.ports.out ?? {}))) continue;
      joined.add(`${source.id}->${target.id}`);
      const key = stepKey(target.id);
      bound.set(key, (bound.get(key) ?? new Set()).add(arg));
      dataEdges.push({
        id: `data:${source.id}.${port}->${target.id}.${arg}`,
        source: String(source.id),
        target: String(target.id),
        sourceHandle: `out:${port}`,
        targetHandle: `in:${arg}`,
        data: {
          invalid: invalidArgs.get(stepKey(target.id))?.has(arg) ?? false,
          family: portLook(sourceBlock.ports.out?.[port]).family,
        },
      });
    }
  }

  const positions = given ?? resolvePositions(steps);
  const stepNodes: StepNode[] = steps.map((step) => {
    const key = stepKey(step.id);
    const block = blockOf(step);
    const problems = problemsByKey.get(key) ?? [];
    const kindLabel = isCondition(step) ? 'Condition' : isForEach(step) ? FOR_EACH_NAME : KIND_LABELS[step.kind];
    const data = stableData(step, {
      step,
      kindLabel,
      problems,
      blockLabel: block?.label ?? runBody(step, runnableWorkflows)?.name ?? null,
      bodyEffect:
        step.kind === 'run_workflow' ? (runBody(step, runnableWorkflows)?.effect ?? step.derivedEffect) : null,
      loopLine: loopLine(step, runBody(step, runnableWorkflows)),
      loopToggle:
        isForEach(step) && step.id > 0 && step.kindConfig.workflowId != null ? { open: openLoops.has(step.id) } : null,
      connection: connectionByBlock.get(`block:${step.kindConfig.block}`) ?? null,
      ports: block
        ? {
            in: portChips(block.ports.in, invalidArgs.get(key) ?? new Set()),
            out: portChips(block.ports.out, new Set()),
          }
        : collectedPorts(step, runBody(step, runnableWorkflows), invalidBindings.get(key) ?? new Set()),
      binding: block
        ? {
            bound: [...(bound.get(key) ?? [])],
            // An inner step of an instance that stores its bindings reads its inputs from the map, not from arguments.
            bindable: step.kindConfig.target !== 'wrapper' && !(step.composite && step.portBindings != null),
          }
        : null,
    });
    return {
      id: String(step.id),
      type: 'step',
      position: positions.get(step.id) as { x: number; y: number },
      // Until React Flow has measured the node (it grows with its content), these keep it in view.
      initialWidth: NODE_WIDTH,
      initialHeight: NODE_HEIGHT,
      data,
      selected: step.id === selectedId,
      draggable: !readOnly,
      connectable: !readOnly,
      deletable: !readOnly,
      ariaLabel: ariaLabel(step, kindLabel, steps, problems.length),
    };
  });

  const {
    edges: bindingEdges,
    justified,
    missing,
  } = bindingEdgesOf({
    steps,
    blocks,
    expanded,
    invalidBindings,
    startOutputs: startOutputs ?? null,
  });
  const ids = new Set(steps.map((s) => s.id));
  const conditions = new Set(steps.filter(isCondition).map((s) => s.id));
  const dependencyEdges: Edge[] = steps.flatMap((to) =>
    to.dependsOnStepIds
      .filter((from) => ids.has(from) && !joined.has(`${from}->${to.id}`) && !justified.has(`${from}->${to.id}`))
      .map((from) => {
        const branch = conditions.has(from) ? branchOf(to, from) : null;
        return {
          id: `dep:${from}->${to.id}`,
          source: String(from),
          target: String(to.id),
          sourceHandle: branch ? `branch:${branch}` : 'out',
          targetHandle: 'in',
          ...(branch
            ? { className: branch === 'then' ? classes.branchThen : classes.branchElse, data: { branch } }
            : {}),
        };
      }),
  );

  const groups = compositeNodes({ steps, blocks, positions, problemsByKey, expanded, readOnly });
  const hidden = new Set(
    [...instancesOf(steps)]
      .filter(([instance]) => !expanded.has(instance))
      .flatMap(([, list]) => list.map((s) => String(s.id))),
  );
  return {
    nodes: stepNodes.filter((n) => !hidden.has(n.id)),
    groups: [...groups.frames, ...groups.collapsed],
    start:
      startOutputs || startError ? startNode(startOutputs ?? [], [...missing], startError, positions, readOnly) : null,
    edges: [...rerouteEdges([...dependencyEdges, ...dataEdges], steps, expanded), ...bindingEdges],
  };
}

interface BindingEdgesInput {
  steps: Step[];
  blocks: ModuleBlock[];
  expanded: ReadonlySet<string>;
  invalidBindings: Map<string, Set<string>>;
  /** The outputs the Start node has a handle for; null while it is not drawn from outputs. */
  startOutputs: StartOutput[] | null;
}

/** The handle a stored context key leaves from: its own output, else the record output it is a field of. */
function contextHandleKey(key: string, provided: string[]): string | null {
  if (provided.includes(key)) return key;
  const parents = provided.filter((k) => key.startsWith(`${k}.`)).sort((a, b) => b.length - a.length);
  return parents[0] ?? null;
}

/** The type of the out port a stored `output` source reads: the block's port, or the group's port it is exposed as. */
function producedType(steps: Step[], blocks: ModuleBlock[], source: { step: number | string; file: string }) {
  const producer = steps.find((s) => namesStep(s.id, source.step));
  if (!producer) return null;
  const blockOf = (key: string | undefined) => blocks.find((b) => b.key === key);
  const exposed = Object.values(blockOf(producer.composite?.ref)?.composite?.ports.out ?? {}).find(
    ({ step, output }) => step === producer.composite?.node && output === source.file,
  );
  if (exposed) return exposed.type;
  const block = producer.kind === 'action' ? blockOf(producer.kindConfig.block) : undefined;
  return block?.ports.out?.[source.file.replace(/\.json$/, '')] ?? null;
}

/**
 * One edge per stored binding, from what it reads to the group's in port. A literal draws none. `justified` holds the
 * producer -> consumer pairs of a binding that created its dependency, so the dependency edge is not drawn twice.
 */
function bindingEdgesOf({ steps, blocks, expanded, invalidBindings, startOutputs }: BindingEdgesInput) {
  const startKeys = startOutputs ? startOutputs.map((o) => o.key) : null;
  const edges: Edge[] = [];
  const missing = new Set<string>();
  const justified = new Set<string>();
  for (const [instance, members] of instancesOf(steps)) {
    const bindings = bindingsOf(members);
    if (!bindings) continue;
    const target = expanded.has(instance) ? frameNodeId(instance) : groupNodeId(instance);
    const blockConsumers = new Map(
      Object.entries(blocks.find((b) => b.key === members[0].composite?.ref)?.composite?.ports.in ?? {}).map(
        ([name, port]) => [name, port.consumers] as const,
      ),
    );
    for (const [port, source] of Object.entries(bindings)) {
      let from: { node: string; handle: string } | null = null;
      let type: string | null = null;
      let notProvided = false;
      if (source.output) {
        from = producerHandle(steps, blocks, expanded, source.output);
        type = producedType(steps, blocks, source.output);
        const producerId = steps.find((s) => namesStep(s.id, source.output?.step as number | string))?.id;
        if (producerId !== undefined && source.creates_dependency === true) {
          const consumers = blockConsumers.get(port) ?? [];
          for (const member of members)
            if (member.composite && consumers.includes(member.composite.node))
              justified.add(`${producerId}->${member.id}`);
        }
      } else if (source.context && startKeys) {
        const key = contextHandleKey(source.context, startKeys);
        if (key === null) missing.add(source.context);
        from = { node: START_NODE_ID, handle: `out:ctx:${key ?? source.context}` };
        type = startOutputs?.find((o) => o.key === key)?.type ?? null;
        notProvided = key === null;
      }
      if (!from) continue;
      edges.push({
        id: `bind:${instance}.${port}`,
        source: from.node,
        target,
        sourceHandle: from.handle,
        targetHandle: `in:${port}`,
        data: {
          invalid: notProvided || members.some((m) => invalidBindings.get(stepKey(m.id))?.has(port)),
          ...(notProvided ? { missing: true } : {}),
          family: portLook(type).family,
        },
      });
    }
  }
  return { edges, justified, missing };
}

/** The Start node, one column left of the left-most step and level with the top-most one. */
function startNode(
  outputs: StartOutput[],
  missing: string[],
  error: boolean,
  positions: Map<number, { x: number; y: number }>,
  readOnly: boolean,
): StartNode {
  const spots = [...positions.values()];
  const rows = outputs.map((output) => ({
    key: output.key,
    type: output.type,
    triggers: output.triggers,
    title: output.label,
    label: `${output.label} (${output.type ?? 'any'}), from ${output.triggers.join(', ')}`,
    handle: `out:ctx:${output.key}`,
  }));
  const gone = missing.map((key) => ({
    key,
    type: null,
    triggers: [],
    title: key,
    label: `${key}, not provided by any trigger`,
    handle: `out:ctx:${key}`,
    missing: true,
  }));
  const all = [...rows, ...gone];
  return {
    id: START_NODE_ID,
    type: 'start',
    position: {
      x: (spots.length > 0 ? Math.min(...spots.map((p) => p.x)) : 0) - NODE_WIDTH - LAYER_GAP,
      y: spots.length > 0 ? Math.min(...spots.map((p) => p.y)) : 0,
    },
    initialWidth: NODE_WIDTH,
    initialHeight: NODE_HEIGHT,
    data: { outputs: all, error },
    draggable: false,
    deletable: false,
    // Selecting it shows its port menus, as a step's show once it is selected.
    selectable: !readOnly,
    connectable: !readOnly,
    ariaLabel: error
      ? 'Start, the trigger outputs could not be loaded'
      : all.length === 0
        ? 'Start, no outputs yet'
        : `Start, outputs: ${all.map((r) => r.label).join('; ')}`,
  };
}

interface CompositeNodeInput {
  steps: Step[];
  blocks: ModuleBlock[];
  positions: Map<number, { x: number; y: number }>;
  problemsByKey: Map<string, WorkflowIssue[]>;
  expanded: ReadonlySet<string>;
  readOnly: boolean;
}

/**
 * Every step of an instance reports the same problem about a binding the instance shares, so it is listed once. A
 * problem about anything else belongs to its step and stays.
 */
function firstOfKind(seen: Set<string>, issue: WorkflowIssue): boolean {
  if (!issue.field.startsWith('bindings.')) return true;
  const key = `${issue.field}|${issue.code}`;
  if (seen.has(key)) return false;
  seen.add(key);
  return true;
}

/** One node per collapsed instance, at the top-left of its steps; one frame behind the steps of each expanded one. */
function compositeNodes({ steps, blocks, positions, problemsByKey, expanded, readOnly }: CompositeNodeInput) {
  const frames: CompositeNode[] = [];
  const collapsed: CompositeNode[] = [];
  for (const [instance, members] of instancesOf(steps)) {
    const summary = summarizeGroup(members, blocks);
    const seen = new Set<string>();
    const problems = members
      .map((step) => ({
        step,
        issues: (problemsByKey.get(stepKey(step.id)) ?? []).filter((issue) => firstOfKind(seen, issue)),
      }))
      .filter(({ issues }) => issues.length > 0);
    const count = problems.reduce((sum, p) => sum + p.issues.length, 0);
    const spots = members.map((s) => positions.get(s.id) as { x: number; y: number });
    const left = Math.min(...spots.map((p) => p.x));
    const top = Math.min(...spots.map((p) => p.y));
    const isExpanded = expanded.has(instance);
    const base = {
      type: 'composite' as const,
      selectable: false,
      draggable: false,
      connectable: !readOnly,
      deletable: false,
    };
    const label = `Group ${summary.label}, ${members.length} ${members.length === 1 ? 'step' : 'steps'}, ${count} ${count === 1 ? 'problem' : 'problems'}`;
    if (isExpanded) {
      const width = Math.max(...spots.map((p) => p.x)) - left + NODE_WIDTH + 2 * FRAME_PADDING;
      const height = Math.max(...spots.map((p) => p.y)) - top + NODE_HEIGHT + FRAME_PADDING + FRAME_HEAD;
      frames.push({
        ...base,
        id: frameNodeId(instance),
        position: { x: left - FRAME_PADDING, y: top - FRAME_HEAD },
        initialWidth: width,
        initialHeight: height,
        style: { width, height },
        zIndex: -1,
        data: { instance, summary, expanded: true, problems },
        ariaLabel: `${label}, expanded`,
      });
    } else {
      collapsed.push({
        ...base,
        id: groupNodeId(instance),
        position: { x: left, y: top },
        initialWidth: NODE_WIDTH,
        initialHeight: COMPOSITE_HEIGHT,
        // Moving the group moves its steps, which the canvas writes when the drag ends.
        selectable: true,
        draggable: !readOnly,
        data: { instance, summary, expanded: false, problems },
        ariaLabel: `${label}, collapsed`,
      });
    }
  }
  return { frames, collapsed };
}

/** What decides how a rendered edge looks and where it is drawn; the canvas re-renders its edges only when this changes. */
export const edgesSignature = (
  edges: (Pick<Edge, 'id' | 'source' | 'target'> &
    Partial<
      Pick<Edge, 'sourceHandle' | 'targetHandle' | 'ariaLabel' | 'selected' | 'className' | 'deletable' | 'data'>
    >)[],
) =>
  edges
    .map(
      (e) =>
        `${e.id}|${e.source}|${e.target}|${e.sourceHandle ?? ''}|${e.targetHandle ?? ''}|${e.ariaLabel ?? ''}|${e.selected ?? ''}|${e.className ?? ''}|${e.deletable ?? ''}|${(e.data as { family?: string } | undefined)?.family ?? ''}`,
    )
    .join('\n');
