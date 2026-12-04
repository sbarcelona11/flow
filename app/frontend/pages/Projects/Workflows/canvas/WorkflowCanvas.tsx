import '@xyflow/react/dist/style.css';

import { Button, Menu, useComputedColorScheme } from '@mantine/core';
import { useReducedMotion } from '@mantine/hooks';
import { notifications } from '@mantine/notifications';
import { IconLayoutDistributeHorizontal, IconPackageExport, IconRepeat } from '@tabler/icons-react';
import {
  applyNodeChanges,
  Background,
  type Connection,
  Controls,
  type Edge,
  type EdgeChange,
  type EdgeTypes,
  type AriaLabelConfig,
  type CoordinateExtent,
  MiniMap,
  type NodeChange,
  type NodeTypes,
  Panel,
  ReactFlow,
  ReactFlowProvider,
  type ReactFlowState,
  useReactFlow,
  useStore,
} from '@xyflow/react';
import {
  type DragEvent,
  type FocusEvent,
  type KeyboardEvent,
  type MouseEvent,
  type ReactNode,
  useCallback,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
} from 'react';

import type { CompanyBlock, ModuleBlock, Node, RunnableWorkflow, Step } from '@/types/generated';

import { AssetPreviewModal } from 'shared/resources/assets/AssetPreviewModal';
import { type PreviewItem, workflowRunAssetToPreviewItem } from 'shared/resources/assets/previewItem';

import { withArgumentLiteral, withoutPortBinding, withPortBinding } from '../actionArguments';
import type { ReviewerOptions } from '../ApprovalReviewersField';
import { BLOCK_DRAG_TYPE } from '../BlockLibrary';
import { withAixle } from '../blockSections';
import {
  CANVAS_LIMIT,
  ungroup as ungroupSteps,
  withProvenance,
  draftBlockStep,
  pinAll,
  withApprovalBefore,
  withBranchDependency,
  withDependency,
  withoutDependency,
  withPositions,
  withStepField,
} from '../builderDraft';
import { frameNodeId, groupNodeId, instanceOfNode, instancesOf, membersOf } from '../composites';
import type { IssueFix, WorkflowIssue } from '../dataFlow';
import { type LibraryEntry, libraryEntries } from '../nodeSearch/nodeLibrary';
import { NodeSearch } from '../nodeSearch/NodeSearch';
import { blockRefusal, routePick } from '../nodeSearch/pickRoute';
import {
  clipToBytes,
  isLegacyInstance,
  type PortSource,
  withFieldLiteral,
  withoutStoredBinding,
  withStoredBinding,
} from '../portBindings';
import type { Selection } from '../SessionTreeNav';
import { type Blocks, isCompositeBlock, projectBlocks } from '../useBlocks';
import type { InsertOptions } from '../useCompositeInsertion';

import { type CanvasActions, CanvasActionsContext, PortStartContext } from './CanvasActions';
import { CanvasPalette } from './CanvasPalette';
import { CompositeNodeComponent } from './CompositeNode';
import {
  type BindingOption,
  bindingOptions,
  bindingRefusalMessage,
  dependencyRefusal,
  dropMessage,
  eligibleDependencies,
  groupPortBindable,
  groupPortTargetStepId,
  type ContextPlan,
  type GroupPlan,
  type HandleType,
  isPortHandle,
  NOT_PORTS,
  pairsFrom,
  branchRefusal,
  planConnection,
  planStartBinding,
  planStoredBinding,
  refusalMessage,
  storedBindingOptions,
  typedOrigin,
  withGroupPortBinding,
  withoutGroupPortBinding,
} from './connections';
import { DataEdge } from './DataEdge';
import { DependencyEdge } from './DependencyEdge';
import { runAfterLinks, typedLink, typedPreset } from './dropLinks';
import { type CanvasNode, edgesSignature, START_NODE_ID, toCanvasGraph } from './graph';
import {
  autoLayout,
  freeSpot,
  LAYER_GAP,
  layoutKey,
  NODE_HEIGHT,
  NODE_WIDTH,
  type Point,
  resolvePositions,
} from './layout';
import { isLoopFrameId, layoutBody, loopFrameId } from './loopBody';
import { LoopFrameNodeComponent } from './LoopBodyFrame';
import { MakeLoopDialog } from './MakeLoopDialog';
import { type OverlayStore, runStateDescriptionId } from './runOverlay';
import { RunOverlayContext } from './RunOverlayContext';
import { SaveAsBlockDialog } from './SaveAsBlockDialog';
import { StartNodeComponent } from './StartNode';
import { StepNodeComponent } from './StepNode';
import { type Made, useConnectionQueue } from './useConnectionQueue';
import { releasedOnPane, useDropSearch } from './useDropSearch';
import { useLoopBodies } from './useLoopBodies';
import { usePortCheck } from './usePortCheck';
import { useRunAnnouncements } from './useRunAnnouncements';
import type { StartOutput } from './useStartOutputs';
import { useTypedSearch } from './useTypedSearch';
import classes from './WorkflowCanvas.module.css';

const NO_NODES: Node[] = [];
type Preset = Record<string, PortSource>;
const NO_RUNNABLE: RunnableWorkflow[] = [];

const nodeTypes: NodeTypes = {
  step: StepNodeComponent,
  composite: CompositeNodeComponent,
  start: StartNodeComponent,
  loopFrame: LoopFrameNodeComponent,
};
const LOOP_FRAME_GAP = 36;
const LOOP_PORT_ROW = 24;
const LOOP_FRAME_HEAD = 40;
const LOOP_FRAME_NOTICE = { width: 240, height: 96 };
const NO_START: StartOutput[] = [];
const edgeTypes: EdgeTypes = { dependency: DependencyEdge, data: DataEdge };
const NODE_EXTENT: CoordinateExtent = [
  [-CANVAS_LIMIT, -CANVAS_LIMIT],
  [CANVAS_LIMIT, CANVAS_LIMIT],
];
const ARROW_KEYS = new Set(['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight']);

const MINIMAP_FROM = 30;
const VISIBLE_ONLY_FROM = 60;

interface InsertTarget {
  afterId: number | null;
  anchor: Point | null;
  /** A position the builder chose, such as a drop point; it wins over a spot beside the anchor. */
  at?: Point | null;
}

interface Props {
  /** Sorted by position. */
  steps: Step[];
  issues: WorkflowIssue[];
  blocks: ModuleBlock[];
  /** Load state of `blocks`, for the palette. */
  blocksStatus?: Blocks['status'];
  /** The company and Aixle lists for the palette; without it the palette offers the project's blocks alone. */
  library?: Blocks;
  /** The nodes of the contract; the palette's Data section lists the Data ones. */
  dataNodes?: Node[];
  /** The company has Logic nodes (Condition); the palette lists them only then. */
  logicEnabled?: boolean;
  /** The workflows a Run a workflow node can run, so a node can name the one it runs. */
  runnableWorkflows?: RunnableWorkflow[];
  /** Starts installing a company block; `insert` adds it where the person picked it, once the install is ready. */
  onInstallBlock?: (entry: CompanyBlock, insert: (block: ModuleBlock) => void) => void;
  actionsEnabled?: boolean;
  /** The palette asks for the blocks when it opens; the builder fetches them lazily. */
  onWantBlocks?: () => void;
  selection: Selection | null;
  readOnly: boolean;
  onSelect: (stepId: number | null) => void;
  /** Draft edits; the builder's own `setSteps`. Ignored while `readOnly`. */
  onStepsChange?: (updater: (steps: Step[]) => Step[]) => void;
  /** Opens the builder's confirm modal; a step is never deleted without it. */
  onRequestDelete?: (stepId: number) => void;
  announce?: (message: string) => void;
  /** The workflow's name, which the body of a new loop is named after. */
  workflowName?: string;
  /** A loop was made on the server; the builder reloads the draft and selects the new For each step. */
  onLoopMade?: (stepId: number) => void;
  /** Changes when the builder removed a step, so focus can return to the canvas. */
  focusSignal?: number;
  /** The builder's fix buttons, so a fix offered in the list view is offered on the node too. */
  fixLabel?: (fix: IssueFix) => string | null;
  onFix?: (stepId: number, fix: IssueFix) => void;
  /** With the workflow's ids, the toolbar offers Save as block, made from the saved steps. */
  projectId?: number | null;
  workflowId?: number;
  /** The draft differs from what is saved. */
  dirty?: boolean;
  /** Inserts a composite block at a canvas position; the builder asks for its inputs first. */
  onInsertComposite?: (block: ModuleBlock, at: Point, after?: number | null, options?: InsertOptions) => void;
  /** A block was made, so the builder's list of blocks is out of date. */
  onBlocksChanged?: () => void;
  /** What the workflow's triggers provide. Given (even empty), the canvas draws the virtual Start node. */
  startOutputs?: StartOutput[];
  /** Loading `startOutputs` failed; the Start node says so and offers a retry. */
  startError?: boolean;
  onRetryStart?: () => void;
  reviewerOptions?: ReviewerOptions;
  /** The contract came back empty, so the node search says some nodes could not be loaded. */
  contractFailed?: boolean;
  /** Whose recent and favourite nodes the node search keeps. */
  userId?: number | null;
  /** The run whose state each node shows; without it the nodes show none. */
  overlayStore?: OverlayStore;
  /** Drawn above the canvas, for what the run's state cannot show on a node. */
  staleBanner?: ReactNode;
}

const noop = () => {};
const selectRfId = (state: ReactFlowState) => state.rfId;

const isGroupEdge = (edge: Pick<Edge, 'id'>) => edge.id.startsWith('grp:');
const isBindEdge = (edge: Pick<Edge, 'id'>) => edge.id.startsWith('bind:');
const isDependencyEdge = (edge: Pick<Edge, 'id'>) => edge.id.startsWith('dep:') || isGroupEdge(edge);

function edgeLabel(edge: Edge, names: Map<string, string>): string {
  const from = names.get(edge.source) ?? 'a step';
  const to = names.get(edge.target) ?? 'a step';
  const branch = (edge.data as { branch?: string } | undefined)?.branch;
  if (isDependencyEdge(edge))
    return branch ? `${to} runs after ${from} on the ${branch} branch` : `${to} runs after ${from}`;
  if (isBindEdge(edge)) {
    const invalid = (edge.data as { invalid?: boolean } | undefined)?.invalid;
    const port = edge.targetHandle?.replace(/^in:/, '');
    const missing = (edge.data as { missing?: boolean } | undefined)?.missing;
    const key = edge.sourceHandle?.replace(/^out:ctx:/, '');
    if (missing) return `${from} feeds ${port} of ${to}, no trigger provides ${key}`;
    return `${from} feeds ${port} of ${to}${invalid ? ', output type does not match' : ''}`;
  }
  const invalid = (edge.data as { invalid?: boolean } | undefined)?.invalid;
  return `${from} feeds ${to}${invalid ? ', output type does not match' : ''}`;
}

const newInstance = (): string =>
  globalThis.crypto?.randomUUID?.() ??
  'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () => Math.floor(Math.random() * 16).toString(16));

const round = (p: Point): Point => ({ x: Math.round(p.x), y: Math.round(p.y) });

const readsFrom = (plan: GroupPlan | ContextPlan) =>
  `${plan.label} now reads ${plan.port} from ${plan.sourceName}: ${plan.sourcePort}`;

/** Whether an answer awaited from now on is still the latest; a queued connection is never overtaken. */
const takeTicket = (counter: { current: number }, queued: boolean): (() => boolean) => {
  if (queued) return () => true;
  const ticket = ++counter.current;
  return () => ticket === counter.current;
};

/** The local nodes for a new graph: React Flow's measurements and an in-flight drag survive it. */
function mergeNodes(next: CanvasNode[], previous: CanvasNode[]): CanvasNode[] {
  const before = new Map(previous.map((n) => [n.id, n]));
  return next.map((node) => {
    const old = before.get(node.id);
    if (!old) return node;
    if (old.dragging) return { ...node, position: old.position, dragging: true, measured: old.measured };
    return old.measured ? { ...node, measured: old.measured } : node;
  });
}

function Canvas({
  steps,
  issues,
  blocks,
  blocksStatus = 'idle',
  library,
  dataNodes = NO_NODES,
  logicEnabled = false,
  runnableWorkflows = NO_RUNNABLE,
  onInstallBlock,
  actionsEnabled = false,
  onWantBlocks = noop,
  selection,
  readOnly,
  onSelect,
  onStepsChange,
  onRequestDelete,
  announce,
  focusSignal = 0,
  fixLabel = () => null,
  onFix = noop,
  projectId = null,
  workflowId,
  workflowName = '',
  onLoopMade,
  dirty = false,
  onInsertComposite,
  onBlocksChanged = noop,
  startOutputs,
  startError = false,
  onRetryStart = noop,
  reviewerOptions,
  contractFailed = false,
  userId = null,
  overlayStore,
  staleBanner,
}: Props) {
  const reducedMotion = useReducedMotion();
  const colorScheme = useComputedColorScheme('light');
  const { fitView, screenToFlowPosition } = useReactFlow();
  const helpId = useId();
  const selectedId = selection?.sessionId ?? null;
  const editable = !readOnly && onStepsChange != null;
  const wiring = editable && actionsEnabled;
  const say = useCallback((message: string) => announce?.(message), [announce]);
  const rfId = useStore(selectRfId);
  useRunAnnouncements(overlayStore, steps, say);

  const structure = layoutKey(steps);
  // Layout depends on structure alone, so renaming a step or editing instructions does not re-run it.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const positions = useMemo(() => resolvePositions(steps), [structure]);

  // Which composite instances show their steps, and which steps are picked for Save as block. Both are view state.
  const selectedInstance = steps.find((s) => s.id === selectedId)?.composite?.instance ?? null;
  const [expanded, setExpanded] = useState<ReadonlySet<string>>(
    () => new Set(selectedInstance ? [selectedInstance] : []),
  );
  // The selected step is always drawn: its group opens when the selection moves into it (the editor can select a step
  // the canvas has hidden). Collapsing it afterwards is the person's choice and stays.
  const selectionKey = `${selectedId}:${selectedInstance}`;
  const [seenSelection, setSeenSelection] = useState(selectionKey);
  if (seenSelection !== selectionKey) {
    setSeenSelection(selectionKey);
    if (selectedInstance && !expanded.has(selectedInstance)) setExpanded(new Set([...expanded, selectedInstance]));
  }
  const [picked, setPicked] = useState<ReadonlySet<number>>(() => new Set());
  const [saveOpen, setSaveOpen] = useState(false);
  const [loopOpen, setLoopOpen] = useState(false);
  const [openLoops, setOpenLoops] = useState<ReadonlySet<number>>(() => new Set());
  const workflowOf = useCallback(
    (stepId: number) => steps.find((s) => s.id === stepId)?.kindConfig.workflowId ?? null,
    [steps],
  );
  const loopBodies = useLoopBodies(projectId, workflowId, openLoops, workflowOf);

  const graph = useMemo(
    () =>
      toCanvasGraph({
        steps,
        issues,
        blocks,
        contractNodes: dataNodes,
        runnableWorkflows,
        selectedId,
        readOnly: !editable,
        expanded,
        openLoops,
        positions,
        startOutputs,
        startError,
      }),
    [
      steps,
      issues,
      blocks,
      dataNodes,
      runnableWorkflows,
      selectedId,
      editable,
      expanded,
      openLoops,
      positions,
      startOutputs,
      startError,
    ],
  );

  // Event handlers read the latest values here, so the context and callbacks below keep their identity.
  const latest = useRef({
    steps,
    positions,
    blocks,
    groups: graph.groups,
    expanded,
    openLoops,
    start: startOutputs ?? NO_START,
  });
  useEffect(() => {
    latest.current = {
      steps,
      positions,
      blocks,
      groups: graph.groups,
      expanded,
      openLoops,
      start: startOutputs ?? NO_START,
    };
  });

  const graphNodes = useMemo<CanvasNode[]>(() => {
    const groups = instancesOf(steps);
    const mark = <N extends CanvasNode>(node: N, on: boolean): N =>
      on
        ? { ...node, className: classes.picked, ariaLabel: `${node.ariaLabel ?? ''}, picked for Save as block` }
        : node;
    const describeRun = <N extends CanvasNode>(node: N): N =>
      overlayStore
        ? {
            ...node,
            domAttributes: {
              ...node.domAttributes,
              // React Flow's own description of a node (the keys it takes) has this id; it does not export the key.
              'aria-describedby': `${runStateDescriptionId(rfId, node.id)} react-flow__node-desc-${rfId}`,
            },
          }
        : node;
    const stepNodes = graph.nodes.map((n) => describeRun(mark(n, picked.has(Number(n.id)))));
    const groupNodes = graph.groups.map((n) => {
      const instance = instanceOfNode(n.id) as string;
      const members = groups.get(instance) ?? [];
      const marked = mark(n, !n.data.expanded && members.length > 0 && members.every((s) => picked.has(s.id)));
      return n.data.expanded ? marked : describeRun(marked);
    });
    const loopFrames = graph.nodes
      .filter((n) => n.data.loopToggle?.open)
      .map((n): CanvasNode => {
        const { step } = n.data;
        const state = loopBodies.stateOf(step.id);
        const shown = state.status === 'ready' && state.body.available ? layoutBody(state.body.steps).size : null;
        const size = shown
          ? { width: Math.max(LOOP_FRAME_NOTICE.width, shown.width + 16), height: LOOP_FRAME_HEAD + shown.height + 8 }
          : LOOP_FRAME_NOTICE;
        const rows = (n.data.ports?.in.length ?? 0) + (n.data.ports?.out.length ?? 0);
        return {
          id: loopFrameId(step.id),
          type: 'loopFrame',
          position: { x: n.position.x, y: n.position.y + NODE_HEIGHT + LOOP_FRAME_GAP + rows * LOOP_PORT_ROW },
          initialWidth: size.width,
          initialHeight: size.height,
          style: { width: size.width },
          selectable: false,
          draggable: false,
          connectable: false,
          deletable: false,
          data: { stepId: step.id, loopName: step.name, status: state.status, body: state.body },
          ariaLabel: `Body of ${step.name}, read only`,
        };
      });
    return [
      ...(graph.start ? [graph.start] : []),
      ...loopFrames,
      ...groupNodes.filter((n) => n.data.expanded),
      ...stepNodes,
      ...groupNodes.filter((n) => !n.data.expanded),
    ];
  }, [graph, picked, steps, loopBodies, overlayStore, rfId]);

  // Nodes are local React Flow state so a drag never touches the draft; it is written once, when the drag ends.
  const [nodes, setNodes] = useState<CanvasNode[]>(graphNodes);
  const [adopted, setAdopted] = useState(graphNodes);
  if (adopted !== graphNodes) {
    setAdopted(graphNodes);
    setNodes((current) => mergeNodes(graphNodes, current));
  }
  const nodesRef = useRef(nodes);
  useEffect(() => {
    nodesRef.current = nodes;
  });

  const nameOf = useCallback((id: number) => latest.current.steps.find((s) => s.id === id)?.name ?? 'A step', []);

  const commitPositions = useCallback(
    (moved: Map<number, Point>) => {
      if (!onStepsChange || moved.size === 0) return;
      const target = new Map([...moved].map(([id, p]) => [id, round(p)]));
      const { positions: resolved } = latest.current;
      const changed = [...target].filter(([id, p]) => {
        const was = resolved.get(id);
        return !was || was.x !== p.x || was.y !== p.y;
      });
      if (changed.length === 0) return;
      onStepsChange((prev) => withPositions(pinAll(prev, resolved), target));
      say(changed.length === 1 ? `${nameOf(changed[0][0])} moved` : `${changed.length} steps moved`);
    },
    [onStepsChange, say, nameOf],
  );

  /** Where each step goes when the given nodes are at the given positions: a group moves all of its steps by its own offset. */
  const movesOf = useCallback((moved: { id: string; position: Point }[]) => {
    const result = new Map<number, Point>();
    const { steps: current, positions: resolved, groups } = latest.current;
    for (const { id, position } of moved) {
      const instance = instanceOfNode(id);
      if (instance === null) {
        result.set(Number(id), position);
        continue;
      }
      const origin = groups.find((g) => g.id === id)?.position;
      if (!origin) continue;
      for (const member of membersOf(current, instance)) {
        const at = resolved.get(member.id);
        if (at) result.set(member.id, { x: at.x + position.x - origin.x, y: at.y + position.y - origin.y });
      }
    }
    return result;
  }, []);

  const dragging = useRef(false);
  const keyMoved = useRef(new Set<string>());
  // A click with Shift held picks a step for Save as block; it never opens the step in the editor.
  const shiftHeld = useRef(false);

  const handleNodesChange = useCallback(
    (changes: NodeChange<CanvasNode>[]) => {
      setNodes((current) => applyNodeChanges(changes, current));
      for (const change of changes) {
        if (
          change.type === 'select' &&
          change.selected &&
          !shiftHeld.current &&
          instanceOfNode(change.id) === null &&
          !isLoopFrameId(change.id) &&
          change.id !== START_NODE_ID
        )
          onSelect(Number(change.id));
        if (change.type === 'position' && change.position && !dragging.current) keyMoved.current.add(change.id);
      }
    },
    [onSelect],
  );

  // One position per key press, written on key-up; the arrow keys themselves are React Flow's.
  const handleKeyUp = useCallback(
    (event: { key: string }) => {
      if (!ARROW_KEYS.has(event.key) || keyMoved.current.size === 0) return;
      const moved = nodesRef.current.filter((node) => keyMoved.current.has(node.id));
      keyMoved.current.clear();
      commitPositions(movesOf(moved));
    },
    [commitPositions, movesOf],
  );

  const handleDragStop = useCallback(
    (_event: unknown, _node: unknown, dragged: CanvasNode[]) => {
      dragging.current = false;
      commitPositions(movesOf(dragged));
    },
    [commitPositions, movesOf],
  );

  const runAfter = useCallback(
    (stepId: number, dependencyId: number) => {
      const current = latest.current.steps;
      const refusal = dependencyRefusal(current, stepId, dependencyId);
      if (refusal) {
        const message = refusalMessage(refusal, nameOf(stepId), nameOf(dependencyId));
        notifications.show({ color: 'red', message });
        say(message);
        return;
      }
      onStepsChange?.((prev) => withDependency(prev, stepId, dependencyId) ?? prev);
      say(`${nameOf(stepId)} now runs after ${nameOf(dependencyId)}`);
    },
    [onStepsChange, say, nameOf],
  );

  const runOnBranch = useCallback(
    (stepId: number, conditionId: number, branch: 'then' | 'else') => {
      const refusal = branchRefusal(latest.current.steps, stepId, conditionId, branch);
      if (refusal) {
        const message =
          refusal === 'exists'
            ? `${nameOf(stepId)} already runs on the ${branch} branch of ${nameOf(conditionId)}`
            : refusalMessage(refusal, nameOf(stepId), nameOf(conditionId));
        notifications.show({ color: 'red', message });
        say(message);
        return;
      }
      onStepsChange?.((prev) => withBranchDependency(prev, stepId, conditionId, branch) ?? prev);
      say(`${nameOf(stepId)} now runs after ${nameOf(conditionId)} on the ${branch} branch`);
    },
    [onStepsChange, say, nameOf],
  );

  const bind = useCallback(
    (stepId: number, argument: string, option: { stepId: number; port: string; file?: string }) => {
      const binding = { from: option.stepId, port: option.port, file: option.file, to: stepId, argument };
      const current = latest.current.steps;
      if (!withPortBinding(current, binding)) {
        const message = bindingRefusalMessage(current, binding);
        notifications.show({ color: 'red', message });
        return;
      }
      onStepsChange?.((prev) => withPortBinding(prev, binding) ?? prev);
      say(`${nameOf(stepId)} now reads ${argument} from ${nameOf(option.stepId)}: ${option.port}`);
    },
    [onStepsChange, say, nameOf],
  );

  const unbind = useCallback(
    (stepId: number, argument: string) => {
      onStepsChange?.((prev) => withoutPortBinding(prev, stepId, argument));
      say(`${nameOf(stepId)} no longer reads ${argument} from another step`);
    },
    [onStepsChange, say, nameOf],
  );

  const portCheck = usePortCheck(projectId);

  const refuse = useCallback(
    (message: string) => {
      notifications.show({ color: 'red', message });
      say(message);
    },
    [say],
  );

  // Only the latest drop or menu choice is applied: an older answer arriving late must not overwrite it. A queued
  // connection takes no ticket: it feeds a node just made, so it neither replaces a person's choice nor is replaced.
  const connectTicket = useRef(0);

  /** Writes a stored binding, after the server has said the types fit. The drag and the "Bind to…" menu both end here. */
  const connectGroup = useCallback(
    async (plan: GroupPlan | ContextPlan, queued = false) => {
      const stillLatest = takeTicket(connectTicket, queued);
      const verdict = await portCheck.ensure(plan.pair);
      if (!stillLatest()) return;
      if (!verdict.ok) {
        refuse(verdict.reason ?? 'These ports cannot be connected');
        return;
      }
      const { steps: current, blocks: known } = latest.current;
      const source = plan.kind === 'group' ? { output: plan.source } : { context: plan.key };
      if (!withStoredBinding(current, known, plan.instance, plan.port, source)) {
        const members = membersOf(current, plan.instance);
        const intact =
          members.length > 0 &&
          !isLegacyInstance(members) &&
          (plan.kind === 'context' || current.some((s) => s.id === plan.source.step));
        refuse(
          intact
            ? refusalMessage('cycle', plan.label, plan.sourceName)
            : `${plan.label} cannot read ${plan.port} from ${plan.sourceName}: the workflow changed while the types were checked`,
        );
        return;
      }
      onStepsChange?.(
        (prev) => withStoredBinding(prev, latest.current.blocks, plan.instance, plan.port, source) ?? prev,
      );
      const note = verdict.note ? ` ${verdict.note}` : '';
      say(`${readsFrom(plan)}.${note}`);
    },
    [portCheck, refuse, onStepsChange, say],
  );

  const handleConnect = useCallback(
    async (connection: Connection, queued = false) => {
      const plan = planConnection(latest.current.steps, latest.current.blocks, connection, latest.current.start);
      if (plan.kind === 'dependency') runAfter(plan.stepId, plan.dependencyId);
      else if (plan.kind === 'branch') runOnBranch(plan.stepId, plan.conditionId, plan.branch);
      else if (plan.kind === 'refused') refuse(plan.message);
      else if (plan.kind === 'group' || plan.kind === 'context') await connectGroup(plan, queued);
      else {
        const stillLatest = takeTicket(connectTicket, queued);
        const verdict = await portCheck.ensure(plan.pair);
        if (!stillLatest()) return;
        if (!verdict.ok) {
          refuse(verdict.reason ?? 'These ports cannot be connected');
          return;
        }
        const { binding } = plan;
        bind(binding.to, binding.argument, {
          stepId: binding.from,
          port: binding.port,
          file: binding.file,
        });
      }
    },
    [runAfter, runOnBranch, refuse, connectGroup, portCheck, bind],
  );

  // Declared after the effect that refreshes `latest`, so a queued connection is planned against the new draft.
  const { queueConnection } = useConnectionQueue(steps, (connection) => void handleConnect(connection, true));

  const groupLabel = useCallback(
    (instance: string) =>
      latest.current.groups.find((g) => instanceOfNode(g.id) === instance)?.data.summary.label ?? 'The group',
    [],
  );

  const { wantSource } = library ?? {};
  const { search, openSearch, closeSearch, showAll, openFromDrop } = useDropSearch({
    editable,
    screenToFlowPosition,
    wantSource,
    originOf: useCallback(
      (nodeId: string, handleId: string | null, type: HandleType) =>
        typedOrigin(latest.current.steps, latest.current.blocks, nodeId, handleId, type, latest.current.start),
      [],
    ),
    nodeName: useCallback(
      (nodeId: string) => {
        if (nodeId === START_NODE_ID) return 'Start';
        const instance = instanceOfNode(nodeId);
        return instance === null ? nameOf(Number(nodeId)) : groupLabel(instance);
      },
      [nameOf, groupLabel],
    ),
  });

  const regionRef = useRef<HTMLDivElement>(null);
  const [searchReturn, setSearchReturn] = useState<HTMLElement | null>(null);
  const endSearch = useCallback(() => {
    closeSearch();
    setSearchReturn(null);
  }, [closeSearch]);
  const newNodeFromPort = useCallback(
    (nodeId: string, handleId: string, returnTo: HTMLElement | null) => {
      const box = regionRef.current?.querySelector(`.react-flow__node[data-id="${nodeId}"]`)?.getBoundingClientRect();
      if (!box) return;
      setSearchReturn(returnTo);
      const out = !handleId.startsWith('in:');
      const anchor = { clientX: out ? box.right : box.left, clientY: box.top };
      const edge = screenToFlowPosition({ x: anchor.clientX, y: anchor.clientY });
      const at = { x: out ? edge.x + LAYER_GAP : edge.x - NODE_WIDTH - LAYER_GAP, y: edge.y };
      openFromDrop(anchor, nodeId, { type: out ? 'source' : 'target', id: handleId }, at);
    },
    [openFromDrop, screenToFlowPosition],
  );

  const handleConnectStart = useCallback(
    (
      _event: unknown,
      {
        nodeId,
        handleId,
        handleType,
      }: { nodeId: string | null; handleId: string | null; handleType: HandleType | null },
    ) => {
      if (!nodeId || !handleType || !(isPortHandle(handleId) || handleId === 'out')) return;
      portCheck.prefetch(
        pairsFrom(
          latest.current.steps,
          latest.current.blocks,
          { nodeId, handleId, type: handleType },
          latest.current.start,
        ),
      );
    },
    [portCheck],
  );

  // A drop React Flow judged invalid never reaches onConnect. Only the reason is shown here; nothing is edited.
  const handleConnectEnd = useCallback(
    (
      event: Parameters<typeof openFromDrop>[0],
      state: {
        isValid: boolean | null;
        fromNode: { id: string } | null;
        toNode: { id: string } | null;
        fromHandle: { type: HandleType; id?: string | null } | null;
        toHandle: { type: HandleType; id?: string | null } | null;
      },
    ) => {
      if (!state.toNode && state.fromNode && state.fromHandle) {
        if (releasedOnPane(event)) openFromDrop(event, state.fromNode.id, state.fromHandle);
        return;
      }
      if (state.isValid === true || !state.fromNode || !state.toNode || !state.fromHandle || !state.toHandle) return;
      const { fromHandle, toHandle } = state;
      if (isPortHandle(fromHandle.id) || isPortHandle(toHandle.id)) {
        if (fromHandle.type === toHandle.type) return refuse(NOT_PORTS);
        const fromIsSource = fromHandle.type === 'source';
        const plan = planConnection(
          latest.current.steps,
          latest.current.blocks,
          {
            source: (fromIsSource ? state.fromNode : state.toNode).id,
            target: (fromIsSource ? state.toNode : state.fromNode).id,
            sourceHandle: (fromIsSource ? fromHandle : toHandle).id,
            targetHandle: (fromIsSource ? toHandle : fromHandle).id,
          },
          latest.current.start,
        );
        if (plan.kind === 'refused') return refuse(plan.message);
        if (plan.kind === 'dependency' || plan.kind === 'branch') return;
        const reason = portCheck.verdict(plan.pair)?.reason;
        if (reason) refuse(reason);
        return;
      }
      const message = dropMessage(latest.current.steps, {
        fromType: fromHandle.type,
        toType: toHandle.type,
        fromId: Number(state.fromNode.id),
        toId: Number(state.toNode.id),
      });
      if (message) refuse(message);
    },
    [refuse, portCheck, openFromDrop],
  );

  const isValidConnection = useCallback(
    (connection: { source: string; target: string; sourceHandle?: string | null; targetHandle?: string | null }) => {
      const plan = planConnection(latest.current.steps, latest.current.blocks, connection, latest.current.start);
      if (plan.kind === 'dependency')
        return dependencyRefusal(latest.current.steps, plan.stepId, plan.dependencyId) === null;
      if (plan.kind === 'branch')
        return branchRefusal(latest.current.steps, plan.stepId, plan.conditionId, plan.branch) === null;
      if (plan.kind === 'refused') return false;
      return portCheck.verdict(plan.pair)?.ok !== false;
    },
    [portCheck],
  );

  const refocus = useRef(false);
  const removeEdges = useCallback(
    (edgeIds: string[]) => {
      const pairs = edgeIds
        .map((id) => /^dep:(-?\d+)->(-?\d+)$/.exec(id))
        .filter((m): m is RegExpExecArray => m !== null)
        .map((m) => ({ from: Number(m[1]), to: Number(m[2]) }));
      const bindings = edgeIds
        .map((id) => /^data:(-?\d+)\.[^.>]+->(-?\d+)\.(.+)$/.exec(id))
        .filter((m): m is RegExpExecArray => m !== null)
        .map((m) => ({ from: Number(m[1]), to: Number(m[2]), argument: m[3] }));
      const stored = edgeIds
        .map((id) => /^bind:([0-9a-f-]{36})\.(.+)$/.exec(id))
        .filter((m): m is RegExpExecArray => m !== null)
        .map((m) => ({ instance: m[1], port: m[2] }));
      if (pairs.length === 0 && bindings.length === 0 && stored.length === 0) return;
      onStepsChange?.((prev) =>
        stored.reduce(
          (acc, { instance, port }) => withoutStoredBinding(acc, latest.current.blocks, instance, port),
          bindings.reduce(
            (acc, { to, argument }) => withoutPortBinding(acc, to, argument),
            pairs.reduce((acc, { from, to }) => withoutDependency(acc, to, from), prev),
          ),
        ),
      );
      refocus.current = true;
      for (const { instance, port } of stored) say(`${groupLabel(instance)} no longer reads ${port}`);
      for (const { from, to } of pairs) say(`${nameOf(to)} no longer runs after ${nameOf(from)}`);
      for (const { from, to, argument } of bindings)
        say(`${nameOf(to)} no longer reads ${argument} from ${nameOf(from)}`);
    },
    [onStepsChange, say, nameOf, groupLabel],
  );

  const [selectedEdgeId, setSelectedEdgeId] = useState<string | null>(null);
  const handleEdgesChange = useCallback((changes: EdgeChange[]) => {
    for (const change of changes) {
      if (change.type === 'select')
        setSelectedEdgeId((current) => (change.selected ? change.id : current === change.id ? null : current));
    }
  }, []);

  if (selectedEdgeId !== null && !graph.edges.some((e) => e.id === selectedEdgeId)) setSelectedEdgeId(null);

  // React Flow's own delete key listens on the whole document, so it would act from any button on the
  // page. Here the key counts only inside the canvas, and a node is deleted through the builder's confirm modal.
  const handleKeyDown = (event: KeyboardEvent<HTMLElement>) => {
    if (!editable || event.defaultPrevented || (event.key !== 'Delete' && event.key !== 'Backspace')) return;
    const target = event.target as HTMLElement;
    if (target.closest('input, textarea, select, [contenteditable="true"], .react-flow__panel')) return;
    const nodeId = target.closest('.react-flow__node')?.getAttribute('data-id');
    const edgeId = target.closest('.react-flow__edge')?.getAttribute('data-id') ?? (nodeId ? null : selectedEdgeId);
    if (edgeId) {
      event.preventDefault();
      removeEdges([edgeId]);
      return;
    }
    const doomed = nodeId ?? nodesRef.current.find((n) => n.selected && instanceOfNode(n.id) === null)?.id;
    // A group is never deleted as one; Ungroup it, then remove the steps.
    if (!doomed || instanceOfNode(doomed) !== null || isLoopFrameId(doomed) || doomed === START_NODE_ID) return;
    event.preventDefault();
    onRequestDelete?.(Number(doomed));
  };

  const pendingFocus = useRef<string | null>(null);

  const placeNew = useCallback(
    (leftOf: Point | null, rightOf: Point | null): Point => {
      const occupied = nodesRef.current.map((n) => n.position);
      if (rightOf) return freeSpot({ x: rightOf.x + NODE_WIDTH + LAYER_GAP, y: rightOf.y }, occupied);
      if (leftOf) return freeSpot({ x: leftOf.x - NODE_WIDTH - LAYER_GAP, y: leftOf.y }, occupied);
      const rect = regionRef.current?.getBoundingClientRect();
      const centre = screenToFlowPosition({
        x: (rect?.left ?? 0) + (rect?.width ?? 0) / 2,
        y: (rect?.top ?? 0) + (rect?.height ?? 0) / 2,
      });
      return freeSpot({ x: centre.x - NODE_WIDTH / 2, y: centre.y - NODE_HEIGHT / 2 }, occupied);
    },
    [screenToFlowPosition],
  );

  /** The selected step, when the draft has it; it may be one the canvas draws inside a collapsed group. */
  const selectedStepId = useCallback(
    (current: Step[]) => (selectedId !== null && current.some((s) => s.id === selectedId) ? selectedId : null),
    [selectedId],
  );

  /** Where an entry picked now goes: after the selected node when there is one. */
  const pickTarget = useCallback((): InsertTarget => {
    const { steps: current, positions: resolved } = latest.current;
    const afterId = selectedStepId(current);
    const anchor =
      afterId === null
        ? null
        : (nodesRef.current.find((n) => n.id === String(afterId))?.position ?? resolved.get(afterId) ?? null);
    return { afterId, anchor };
  }, [selectedStepId]);

  /** Adds the step the palette entry makes at `target` (the selection when omitted), and selects and focuses it. */
  const addFromPalette = useCallback(
    (make: (current: Step[], at: Point) => Step, target?: InsertTarget, onMade?: (made: Made) => void) => {
      if (!onStepsChange) return;
      const { steps: current, positions: resolved } = latest.current;
      const picked = target ?? pickTarget();
      const afterId = picked.afterId !== null && current.some((s) => s.id === picked.afterId) ? picked.afterId : null;
      const step = make(current, picked.at ?? placeNew(null, picked.anchor));
      onStepsChange((prev) => {
        const next = [...pinAll(prev, resolved), step];
        return afterId !== null ? (withDependency(next, step.id, afterId) ?? next) : next;
      });
      pendingFocus.current = String(step.id);
      onSelect(step.id);
      say(`${step.name} added${afterId !== null ? `, runs after ${nameOf(afterId)}` : ''}`);
      onMade?.({ kind: 'step', stepId: step.id });
    },
    [onStepsChange, pickTarget, placeNew, onSelect, say, nameOf],
  );

  /** Inserts a composite block; `onMade` hears of its group once the expansion is in the draft. */
  const insertComposite = useCallback(
    (block: ModuleBlock, target: InsertTarget, onMade?: (made: Made) => void, preset?: Preset) => {
      const then = (added: Step[]) => {
        const instance = added[0]?.composite?.instance;
        if (instance) onMade?.({ kind: 'group', instance });
      };
      const at = target.at ?? placeNew(null, target.anchor);
      if (onMade || preset)
        onInsertComposite?.(block, at, target.afterId, { ...(onMade ? { then } : {}), ...(preset ? { preset } : {}) });
      else onInsertComposite?.(block, at, target.afterId);
    },
    [onInsertComposite, placeNew],
  );

  const installBlockHere = useCallback(
    (entry: CompanyBlock, target: InsertTarget = pickTarget(), onMade?: (made: Made) => void, preset?: Preset) => {
      if (!onInstallBlock) return;
      onInstallBlock(entry, (block) => {
        if (!isCompositeBlock(block)) {
          addFromPalette((current, at) => draftBlockStep(current, block, at), target, onMade);
          return;
        }
        if (target.afterId !== null && !latest.current.steps.some((step) => step.id === target.afterId)) {
          say(`${block.label} was not added: the step it was to follow is no longer there`);
          return;
        }
        insertComposite(block, target, onMade, preset);
      });
    },
    [onInstallBlock, pickTarget, insertComposite, addFromPalette, say],
  );

  const addBlock = useCallback(
    (block: ModuleBlock, target: InsertTarget, onMade?: (made: Made) => void, preset?: Preset) => {
      const refusal = blockRefusal(block);
      if (refusal) say(refusal);
      else if (isCompositeBlock(block)) insertComposite(block, target, onMade, preset);
      else addFromPalette((current, at) => draftBlockStep(current, block, at), target, onMade);
    },
    [say, insertComposite, addFromPalette],
  );

  const knownBlock = useCallback(
    (key: string) =>
      withAixle(library?.blocks ?? latest.current.blocks, library?.aixle ?? []).find((block) => block.key === key),
    [library],
  );

  const entries = useMemo(
    () =>
      libraryEntries({
        nodes: dataNodes,
        blocks: library?.blocks ?? blocks,
        company: library?.company ?? [],
        actionsEnabled,
        logicEnabled,
        canInsertComposites: onInsertComposite !== undefined,
      }),
    [dataNodes, library, blocks, actionsEnabled, logicEnabled, onInsertComposite],
  );

  const addEntry = useCallback(
    (entry: LibraryEntry, target: InsertTarget = pickTarget(), onMade?: (made: Made) => void, preset?: Preset) => {
      const picked = routePick(entry, {
        find: knownBlock,
        status: library?.status ?? blocksStatus,
        aixleStatus: library?.aixleStatus ?? 'idle',
      });
      if (picked.route === 'draft') addFromPalette(picked.make, target, onMade);
      else if (picked.route === 'install') installBlockHere(picked.entry, target, onMade, preset);
      else if (picked.route === 'block') addBlock(picked.block, target, onMade, preset);
      else say(picked.message);
    },
    [pickTarget, addFromPalette, installBlockHere, knownBlock, addBlock, say, library, blocksStatus],
  );

  const searchRef = useRef<HTMLDivElement>(null);
  const allBlocks = useMemo(() => withAixle(library?.blocks ?? blocks, library?.aixle ?? []), [library, blocks]);
  const dropFrom = search !== null && search !== 'centred' ? search.from : undefined;
  const typed = useTypedSearch(dropFrom?.kind === 'typed' ? dropFrom.origin : null, entries, allBlocks, portCheck);

  /** Inserts at the search's place; a search opened by a dropped wire also connects the new node to where it started. */
  const pickFromSearch = (entry: LibraryEntry, port?: string) => {
    if (search === null || search === 'centred') {
      addEntry(entry);
      return;
    }
    const at = freeSpot(
      search.at,
      nodesRef.current.map((n) => n.position),
    );
    const target = { afterId: null, anchor: null, at };
    const { from } = search;
    if (from?.kind === 'plain' && from.side === 'out') addEntry(entry, { ...target, afterId: from.stepId });
    else if (from?.kind === 'plain')
      addEntry(entry, target, (made) =>
        queueConnection(made, (ready) => runAfterLinks(latest.current.steps, ready, from.stepId)),
      );
    else if (from?.kind === 'typed' && port !== undefined) {
      const { origin } = from;
      const pair = typed?.pairOf(entry.id, port);
      // A preset skips the type check the queued connection makes, so only a pair the server already allowed takes it.
      const preset = pair && portCheck.verdict(pair)?.ok ? typedPreset(origin, port) : undefined;
      addEntry(
        entry,
        target,
        (made) => {
          if (made.kind === 'group' && preset) {
            // The preset made the binding already; only the sentence a connection would have said is left.
            queueConnection(made, (ready) => {
              const plan = planConnection(
                latest.current.steps,
                latest.current.blocks,
                typedLink(origin, port, ready),
                latest.current.start,
              );
              if (plan.kind === 'group' || plan.kind === 'context') say(readsFrom(plan));
              return [];
            });
            return;
          }
          queueConnection(made, (ready) => typedLink(origin, port, ready));
        },
        preset,
      );
    } else addEntry(entry, target);
  };

  useEffect(() => {
    if (search === null) return;
    const away = (event: PointerEvent) => {
      if (!(event.target instanceof Element && searchRef.current?.contains(event.target))) endSearch();
    };
    document.addEventListener('pointerdown', away, true);
    return () => document.removeEventListener('pointerdown', away, true);
  }, [search, endSearch]);

  // Space selects a focused node or presses a focused button, so it opens the search only from the canvas itself.
  const handleSearchKey = (event: KeyboardEvent<HTMLElement>) => {
    if (!editable || event.defaultPrevented || event.ctrlKey || event.metaKey || event.altKey) return;
    if (event.key !== '/' && event.key !== ' ') return;
    const target = event.target as HTMLElement;
    if (!event.currentTarget.contains(target) || searchRef.current?.contains(target)) return;
    if (target.isContentEditable || target.closest('input, textarea, select')) return;
    const onCanvas =
      target === event.currentTarget ||
      target.classList.contains('react-flow') ||
      target.classList.contains('react-flow__pane');
    if (event.key === ' ' && !onCanvas) return;
    event.preventDefault();
    openSearch(null);
  };

  const handlePaneDoubleClick = (event: MouseEvent<HTMLDivElement>) => {
    if (!editable || !(event.target instanceof Element) || !event.target.classList.contains('react-flow__pane')) return;
    openSearch({ x: event.clientX, y: event.clientY });
  };

  const [dropActive, setDropActive] = useState(false);
  const droppable = editable && actionsEnabled;
  const acceptsDrag = (event: DragEvent<HTMLElement>) =>
    droppable &&
    event.dataTransfer.types.includes(BLOCK_DRAG_TYPE) &&
    !(event.target instanceof Element && event.target.closest('[data-block-palette]'));

  const handleBlockDragOver = (event: DragEvent<HTMLElement>) => {
    if (!acceptsDrag(event)) return;
    event.preventDefault();
    event.dataTransfer.dropEffect = 'copy';
    setDropActive(true);
  };

  const handleBlockDragLeave = (event: DragEvent<HTMLElement>) => {
    if (event.relatedTarget instanceof Node && event.currentTarget.contains(event.relatedTarget)) return;
    setDropActive(false);
  };

  /** Inserts through the paths a click takes, at the drop point and with nothing to follow. */
  const handleBlockDrop = (event: DragEvent<HTMLElement>) => {
    if (!acceptsDrag(event)) return;
    event.preventDefault();
    setDropActive(false);
    const block = knownBlock(event.dataTransfer.getData(BLOCK_DRAG_TYPE));
    if (!block) return;
    addBlock(block, { afterId: null, anchor: null, at: screenToFlowPosition({ x: event.clientX, y: event.clientY }) });
  };

  const addApprovalBefore = useCallback(
    (actionId: number) => {
      if (!onStepsChange) return;
      const { steps: current, positions: resolved } = latest.current;
      const result = withApprovalBefore(pinAll(current, resolved), actionId);
      if (!result) return;
      const at = placeNew(resolved.get(actionId) ?? null, null);
      const { approval } = result;
      onStepsChange((prev) => {
        const made = withApprovalBefore(pinAll(prev, resolved), actionId);
        return made ? withPositions(made.steps, new Map([[made.approval.id, at]])) : prev;
      });
      pendingFocus.current = String(approval.id);
      onSelect(approval.id);
      say(`${approval.name} added before ${nameOf(actionId)}`);
    },
    [onStepsChange, placeNew, onSelect, say, nameOf],
  );

  const toggleGroup = useCallback(
    (instance: string) => {
      const opening = !latest.current.expanded.has(instance);
      setExpanded((was) => {
        const next = new Set(was);
        if (opening) next.add(instance);
        else next.delete(instance);
        return next;
      });
      pendingFocus.current = opening ? frameNodeId(instance) : groupNodeId(instance);
      say(`${groupLabel(instance)} ${opening ? 'expanded' : 'collapsed'}`);
    },
    [say, groupLabel],
  );

  const toggleLoop = useCallback(
    (stepId: number) => {
      const opening = !latest.current.openLoops.has(stepId);
      setOpenLoops((was) => {
        const next = new Set(was);
        if (opening) next.add(stepId);
        else next.delete(stepId);
        return next;
      });
      say(`The body of ${nameOf(stepId)} ${opening ? 'shown' : 'hidden'}`);
    },
    [say, nameOf],
  );

  const ungroup = useCallback(
    (instance: string) => {
      const first = membersOf(latest.current.steps, instance)[0];
      const label = groupLabel(instance);
      onStepsChange?.((prev) => ungroupSteps(prev, instance));
      setExpanded((was) => {
        const next = new Set(was);
        next.delete(instance);
        return next;
      });
      if (first) pendingFocus.current = String(first.id);
      say(`${label} ungrouped. Its steps stay in the workflow.`);
    },
    [onStepsChange, say, groupLabel],
  );

  const bindGroupPort = useCallback(
    (instance: string, port: string, option: BindingOption) => {
      const { steps: current, blocks: known } = latest.current;
      const label = groupLabel(instance);
      if (!withGroupPortBinding(current, known, instance, port, option)) {
        const message = `${label} cannot read ${port} from ${option.stepName}: that would make the workflow loop back on itself, or the step cannot read step outputs`;
        notifications.show({ color: 'red', message });
        say(message);
        return;
      }
      onStepsChange?.((prev) => withGroupPortBinding(prev, latest.current.blocks, instance, port, option) ?? prev);
      say(`${label} now reads ${port} from ${option.stepName}: ${option.port}`);
    },
    [onStepsChange, say, groupLabel],
  );

  const unbindGroupPort = useCallback(
    (instance: string, port: string) => {
      onStepsChange?.((prev) => withoutGroupPortBinding(prev, latest.current.blocks, instance, port));
      say(`${groupLabel(instance)} no longer reads ${port} from another step`);
    },
    [onStepsChange, say, groupLabel],
  );

  const bindStoredPort = useCallback(
    (instance: string, port: string, option: BindingOption) => {
      const plan = planStoredBinding(latest.current.steps, latest.current.blocks, instance, port, option);
      if (plan) void connectGroup(plan);
    },
    [connectGroup],
  );

  const bindStartOutput = useCallback(
    (instance: string, port: string, output: StartOutput) => {
      const plan = planStartBinding(latest.current.steps, latest.current.blocks, instance, port, output);
      if (plan) void connectGroup(plan);
    },
    [connectGroup],
  );

  const setStoredLiteral = useCallback(
    (instance: string, port: string, text: string) => {
      const source = { literal: clipToBytes(text) };
      if (!withStoredBinding(latest.current.steps, latest.current.blocks, instance, port, source)) return;
      onStepsChange?.((prev) => withStoredBinding(prev, latest.current.blocks, instance, port, source) ?? prev);
      say(`${groupLabel(instance)} now reads ${port} as the value you typed`);
    },
    [onStepsChange, say, groupLabel],
  );

  const typeStoredLiteral = useCallback(
    (instance: string, port: string, text: string | undefined) => {
      if (!withFieldLiteral(latest.current.steps, latest.current.blocks, instance, port, text)) return;
      onStepsChange?.((prev) => withFieldLiteral(prev, latest.current.blocks, instance, port, text) ?? prev);
      say(
        text === undefined
          ? `${groupLabel(instance)} no longer reads ${port}`
          : `${groupLabel(instance)} now reads ${port} as the value you typed`,
      );
    },
    [onStepsChange, say, groupLabel],
  );

  const unbindStoredPort = useCallback(
    (instance: string, port: string) => {
      onStepsChange?.((prev) => withoutStoredBinding(prev, latest.current.blocks, instance, port));
      say(`${groupLabel(instance)} no longer reads ${port}`);
    },
    [onStepsChange, say, groupLabel],
  );

  const updateStepField = useCallback(
    (stepId: number, field: string, value: unknown) =>
      onStepsChange?.((prev) => withStepField(prev, stepId, field, value)),
    [onStepsChange],
  );

  const setArgumentLiteral = useCallback(
    (stepId: number, argument: string, value: unknown) =>
      onStepsChange?.((prev) => withArgumentLiteral(prev, stepId, argument, value)),
    [onStepsChange],
  );

  const [outputsShown, setOutputsShown] = useState<{ items: PreviewItem[]; index: number } | null>(null);
  const openOutputs = useCallback(
    (stepId: number) => {
      const outputs = overlayStore?.get(stepId)?.outputs ?? [];
      if (outputs.length > 0) setOutputsShown({ items: outputs.map(workflowRunAssetToPreviewItem), index: 0 });
    },
    [overlayStore],
  );

  const actions = useMemo<CanvasActions>(
    () => ({
      editable,
      eligible: (stepId) => eligibleDependencies(latest.current.steps, stepId).map((s) => ({ id: s.id, name: s.name })),
      runAfter,
      removeEdge: (edgeId) => removeEdges([edgeId]),
      addApprovalBefore,
      bindingOptions: (stepId) => bindingOptions(latest.current.steps, latest.current.blocks, stepId),
      bind,
      unbind,
      fixLabel: editable ? fixLabel : () => null,
      applyFix: onFix,
      toggleGroup,
      toggleLoop,
      retryLoopBody: loopBodies.retry,
      ungroup,
      groupPortBindable: (instance, port) =>
        groupPortBindable(latest.current.steps, latest.current.blocks, instance, port),
      groupBindingOptions: (instance, port) => {
        const { steps: current, blocks: known } = latest.current;
        const target = groupPortTargetStepId(current, known, instance, port);
        if (target === null) return [];
        const own = new Set(membersOf(current, instance).map((s) => s.id));
        return bindingOptions(current, known, target).filter((option) => !own.has(option.stepId));
      },
      bindGroupPort,
      unbindGroupPort,
      wiring,
      storedBindingOptions: (instance, port) =>
        storedBindingOptions(latest.current.steps, latest.current.blocks, instance, port),
      bindStoredPort,
      startBindingOptions: () => latest.current.start,
      bindStartOutput,
      retryStart: onRetryStart,
      reviewerOptions,
      setStoredLiteral,
      typeStoredLiteral,
      setArgumentLiteral,
      unbindStoredPort,
      newNodeFromPort,
      updateStepField,
      openStep: onSelect,
      openOutputs,
    }),
    [
      openOutputs,
      newNodeFromPort,
      updateStepField,
      onSelect,
      wiring,
      reviewerOptions,
      onRetryStart,
      bindStoredPort,
      bindStartOutput,
      setStoredLiteral,
      typeStoredLiteral,
      setArgumentLiteral,
      unbindStoredPort,
      editable,
      runAfter,
      removeEdges,
      addApprovalBefore,
      bind,
      unbind,
      fixLabel,
      onFix,
      toggleGroup,
      toggleLoop,
      loopBodies.retry,
      ungroup,
      bindGroupPort,
      unbindGroupPort,
    ],
  );

  const canStartFromPort = useCallback(
    (nodeId: string, handleId: string) =>
      typedOrigin(
        steps,
        blocks,
        nodeId,
        handleId,
        handleId.startsWith('in:') ? 'target' : 'source',
        startOutputs ?? NO_START,
      ) !== null,
    [steps, blocks, startOutputs],
  );

  const names = new Map([
    [START_NODE_ID, 'Start'],
    ...steps.map((s) => [String(s.id), s.name] as const),
    ...graph.groups.map((g) => [g.id, g.data.summary.label] as const),
  ]);
  const decorated = graph.edges.map((edge) => {
    const label = edgeLabel(edge, names);
    const invalid = (edge.data as { invalid?: boolean } | undefined)?.invalid;
    return {
      ...edge,
      type: isDependencyEdge(edge) ? 'dependency' : 'data',
      ariaLabel: label,
      animated: false,
      // A binding can be removed only where it could be made again: with port wiring on.
      deletable: editable && !isGroupEdge(edge) && (!isBindEdge(edge) || wiring),
      selected: edge.id === selectedEdgeId,
      // An edge to a group stands for several steps; it is changed by expanding the group.
      selectable: !isGroupEdge(edge) && (!isBindEdge(edge) || wiring),
      className: invalid ? classes.edgeInvalid : edge.className,
      data: { ...edge.data, label },
    } satisfies Edge;
  });
  // The edges change only when their ids, labels, validity or selection do, not on every keystroke in a step.
  const edgesKey = edgesSignature(decorated);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const edges = useMemo<Edge[]>(() => decorated, [edgesKey]);

  /** Picks the steps a node stands for, or lets them go when they are all picked already. */
  const togglePick = useCallback(
    (nodeId: string) => {
      const instance = instanceOfNode(nodeId);
      const ids = instance === null ? [Number(nodeId)] : membersOf(latest.current.steps, instance).map((s) => s.id);
      setPicked((was) => {
        const next = new Set(was);
        const all = ids.every((id) => next.has(id));
        for (const id of ids) {
          if (all) next.delete(id);
          else next.add(id);
        }
        return next;
      });
      const total = ids.length;
      say(`${total === 1 ? nameOf(ids[0]) : groupLabel(instance ?? '')} picked for Save as block, or let go`);
    },
    [say, nameOf, groupLabel],
  );

  const [loopMenu, setLoopMenu] = useState<{ x: number; y: number } | null>(null);

  /** The same Make loop as the toolbar's, on the step under the pointer (or the focused one, from the keyboard's menu key). */
  const handleNodeContextMenu = (event: MouseEvent, node: { id: string }) => {
    const id = Number(node.id);
    if (!editable || !logicEnabled || projectId == null || workflowId == null) return;
    if (isLoopFrameId(node.id) || node.id === START_NODE_ID || instanceOfNode(node.id) !== null) return;
    if (!(id > 0) || !steps.some((s) => s.id === id)) return;
    event.preventDefault();
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const fromKeyboard = event.clientX === 0 && event.clientY === 0;
    if (!picked.has(id)) setPicked(new Set([id]));
    setLoopMenu({ x: fromKeyboard ? rect.left : event.clientX, y: fromKeyboard ? rect.bottom : event.clientY });
  };

  const handleNodeClick = (event: { shiftKey: boolean }, node: { id: string }) => {
    if (node.id === START_NODE_ID || isLoopFrameId(node.id)) return;
    if (event.shiftKey && editable) {
      togglePick(node.id);
      return;
    }
    if (picked.size > 0) setPicked(new Set());
    if (instanceOfNode(node.id) === null) onSelect(Number(node.id));
  };

  /** The picks that are still steps of the draft and saved, which is what the dialog takes. */
  const usablePicks = [...picked].filter((id) => id > 0 && steps.some((s) => s.id === id));

  /** What Make loop would take: the picks, else the step selected with the keyboard or a click. */
  const loopSelection =
    usablePicks.length > 0
      ? usablePicks
      : selectedId !== null && selectedId > 0 && steps.some((s) => s.id === selectedId)
        ? [selectedId]
        : [];
  const canMakeLoop = editable && logicEnabled && projectId != null && workflowId != null && loopSelection.length > 0;

  const canSaveAsBlock = editable && actionsEnabled && projectId != null && workflowId != null;

  const startShown = startOutputs != null || startError;
  const startWasShown = useRef(startShown);
  const viewMovedByPerson = useRef(false);
  useEffect(() => {
    if (startShown && !startWasShown.current && !viewMovedByPerson.current) void fitView({ duration: 0 });
    startWasShown.current = startShown;
  }, [startShown, fitView]);

  const [tidied, setTidied] = useState(0);
  const tidyUp = () => {
    onStepsChange?.((prev) => withPositions(prev, new Map([...autoLayout(prev)].map(([id, p]) => [id, round(p)]))));
    setTidied((n) => n + 1);
    say('Layout tidied');
  };
  useEffect(() => {
    if (tidied > 0) void fitView({ duration: reducedMotion ? 0 : 200 });
  }, [tidied, fitView, reducedMotion]);

  // Off-screen nodes are not in the DOM, so they would drop out of the Tab order. While focus is
  // inside the canvas every node is rendered.
  const [focusWithin, setFocusWithin] = useState(false);
  const handleBlur = (event: FocusEvent<HTMLElement>) => {
    if (!event.currentTarget.contains(event.relatedTarget)) setFocusWithin(false);
  };

  // Removing the focused node or edge drops focus to the page; it goes back to the canvas region.
  const idsKey = steps.map((s) => s.id).join(',');
  useEffect(() => {
    const lost = !document.activeElement || document.activeElement === document.body;
    if (refocus.current || (focusWithin && lost)) regionRef.current?.focus();
    refocus.current = false;
  }, [idsKey, edgesKey, focusWithin]);
  useEffect(() => {
    const id = pendingFocus.current;
    if (id === null) return;
    const element = Array.from(regionRef.current?.querySelectorAll<HTMLElement>('.react-flow__node') ?? []).find(
      (node) => node.dataset.id === id,
    );
    if (!element) return;
    element.focus();
    pendingFocus.current = null;
  }, [nodes]);
  useEffect(() => {
    if (focusSignal > 0) regionRef.current?.focus();
  }, [focusSignal]);

  const nodeHelp = editable
    ? 'Press Enter or Space to select this step. Then arrow keys move it, and Delete asks to remove it.'
    : 'Press Enter or Space to select this step.';
  const ariaLabelConfig = useMemo<Partial<AriaLabelConfig>>(
    () => ({
      // React Flow shows `default` when its keyboard support is off and `keyboardDisabled` when it is on, so both say the same.
      'node.a11yDescription.default': nodeHelp,
      'node.a11yDescription.keyboardDisabled': nodeHelp,
      // Our own live region announces the move once the key is released.
      'node.a11yDescription.ariaLiveMessage': () => '',
      'edge.a11yDescription.default': editable
        ? 'Press Enter or Space to select this connection. A dependency or a port binding can then be removed with Delete.'
        : 'Press Enter or Space to select this connection.',
    }),
    [editable, nodeHelp],
  );

  return (
    <div
      ref={regionRef}
      tabIndex={-1}
      role="region"
      aria-label="Workflow canvas"
      aria-describedby={helpId}
      className={classes.region}
      data-drop-active={dropActive || undefined}
      onDragOver={handleBlockDragOver}
      onDragLeave={handleBlockDragLeave}
      onDrop={handleBlockDrop}
      onKeyDown={handleSearchKey}
      onFocus={() => setFocusWithin(true)}
      onBlur={handleBlur}
      onMouseDownCapture={(event) => {
        shiftHeld.current = event.shiftKey;
      }}
      // Shift only counts for the click it was held for; a key press (Enter selecting a focused node) never inherits it.
      onKeyDownCapture={() => {
        shiftHeld.current = false;
      }}
      onClick={() => {
        shiftHeld.current = false;
      }}
      onClickCapture={(event) => {
        shiftHeld.current = event.shiftKey;
      }}
    >
      <p id={helpId} className="app-visually-hidden">
        {editable
          ? 'Tab moves between steps. Enter selects the focused step and opens it in the editor. With a step selected, arrow keys move it, Delete removes it after you confirm, and the Run after button next to its name connects it to another step. Select a dependency or a port binding and press Delete to remove it. Press / to search for a node to add, or Space when the canvas itself has focus; double-click an empty spot to add one there.'
          : 'Tab moves between steps. Enter opens the focused step in the editor.'}
      </p>
      <CanvasActionsContext.Provider value={actions}>
        <PortStartContext.Provider value={canStartFromPort}>
          <RunOverlayContext.Provider value={overlayStore ?? null}>
            <ReactFlow
              nodes={nodes}
              edges={edges}
              nodeTypes={nodeTypes}
              edgeTypes={edgeTypes}
              colorMode={colorScheme}
              nodesDraggable={editable}
              nodesConnectable={editable}
              elementsSelectable
              deleteKeyCode={null}
              panActivationKeyCode={null}
              zoomOnDoubleClick={false}
              onDoubleClick={handlePaneDoubleClick}
              nodeExtent={NODE_EXTENT}
              ariaLabelConfig={ariaLabelConfig}
              fitView
              fitViewOptions={{ duration: 0 }}
              minZoom={0.1}
              onlyRenderVisibleElements={graph.nodes.length > VISIBLE_ONLY_FROM && !focusWithin}
              onMoveStart={(event) => {
                if (event) viewMovedByPerson.current = true;
              }}
              onKeyDown={handleKeyDown}
              onKeyUp={handleKeyUp}
              onNodesChange={handleNodesChange}
              onEdgesChange={handleEdgesChange}
              onNodeClick={handleNodeClick}
              onNodeContextMenu={handleNodeContextMenu}
              onNodeDragStart={() => {
                dragging.current = true;
              }}
              onNodeDragStop={handleDragStop}
              onConnect={handleConnect}
              onConnectStart={handleConnectStart}
              onConnectEnd={handleConnectEnd}
              isValidConnection={isValidConnection}
              proOptions={{ hideAttribution: true }}
            >
              <Background />
              <Controls
                showInteractive={false}
                aria-label="Canvas controls"
                fitViewOptions={{ duration: reducedMotion ? 0 : 200 }}
              />
              {graph.nodes.length > MINIMAP_FROM && <MiniMap pannable zoomable ariaLabel="Workflow overview" />}
              {editable && (
                <Panel position="top-left" className={classes.paletteDock}>
                  <CanvasPalette
                    actionsEnabled={actionsEnabled}
                    blocks={library ?? projectBlocks(blocksStatus, blocks)}
                    projectId={projectId}
                    onInstallBlock={(entry) => installBlockHere(entry)}
                    onWantBlocks={onWantBlocks}
                    entries={entries}
                    onPick={(entry) => addEntry(entry)}
                    onSearch={() => openSearch(null)}
                    onAddBlock={(block) => addFromPalette((current, at) => draftBlockStep(current, block, at))}
                    onAddComposite={onInsertComposite ? (block) => addBlock(block, pickTarget()) : undefined}
                    readOnly={!editable}
                  />
                </Panel>
              )}
              {editable && (
                <Panel position="top-right" className={classes.tidy}>
                  {canSaveAsBlock && (
                    <>
                      {usablePicks.length > 0 && (
                        <span
                          className={classes.pickedNote}
                        >{`${usablePicks.length} ${usablePicks.length === 1 ? 'step' : 'steps'} picked`}</span>
                      )}
                      <Button
                        size="xs"
                        variant="default"
                        mr="xs"
                        leftSection={<IconPackageExport size={14} aria-hidden />}
                        onClick={() => setSaveOpen(true)}
                      >
                        Save as block
                      </Button>
                    </>
                  )}
                  {canMakeLoop && (
                    <Button
                      size="xs"
                      variant="default"
                      mr="xs"
                      leftSection={<IconRepeat size={14} aria-hidden />}
                      onClick={() => setLoopOpen(true)}
                    >
                      Make loop
                    </Button>
                  )}
                  <Button
                    size="xs"
                    variant="default"
                    leftSection={<IconLayoutDistributeHorizontal size={14} aria-hidden />}
                    onClick={tidyUp}
                  >
                    Tidy up
                  </Button>
                </Panel>
              )}
              {staleBanner && (
                <Panel position="top-center" className={classes.staleBanner}>
                  {staleBanner}
                </Panel>
              )}
            </ReactFlow>
          </RunOverlayContext.Provider>
        </PortStartContext.Provider>
      </CanvasActionsContext.Provider>
      <div ref={searchRef}>
        <NodeSearch
          opened={editable && search !== null}
          anchor={search === null || search === 'centred' ? null : search.anchor}
          entries={entries}
          typed={
            dropFrom?.kind === 'typed' && typed
              ? { title: dropFrom.title, status: typed.status, offers: typed.offers, onShowAll: showAll }
              : null
          }
          contractFailed={contractFailed}
          userId={userId}
          projectId={projectId}
          onPick={pickFromSearch}
          onClose={endSearch}
          restoreFocus={false}
          returnFocusTo={searchReturn}
        />
      </div>
      <Menu
        opened={loopMenu !== null}
        onChange={(open) => {
          if (!open) setLoopMenu(null);
        }}
        position="bottom-start"
        withinPortal
      >
        <Menu.Target>
          <span
            aria-hidden
            style={{ position: 'fixed', left: loopMenu?.x ?? 0, top: loopMenu?.y ?? 0, width: 1, height: 1 }}
          />
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Item
            leftSection={<IconRepeat size={14} aria-hidden />}
            onClick={() => {
              setLoopMenu(null);
              setLoopOpen(true);
            }}
          >
            Make loop
          </Menu.Item>
        </Menu.Dropdown>
      </Menu>
      {loopOpen && canMakeLoop && (
        <MakeLoopDialog
          projectId={projectId as number}
          workflowId={workflowId as number}
          workflowName={workflowName}
          steps={steps}
          initialSelected={loopSelection}
          dirty={dirty}
          startOutputs={startOutputs ?? NO_START}
          onClose={() => setLoopOpen(false)}
          onMade={(stepId) => {
            setPicked(new Set());
            say('Loop made. The workflow is reloading.');
            onLoopMade?.(stepId);
          }}
        />
      )}
      {outputsShown && (
        <AssetPreviewModal
          items={outputsShown.items}
          index={outputsShown.index}
          onIndexChange={(index) => setOutputsShown({ ...outputsShown, index })}
          onClose={() => setOutputsShown(null)}
        />
      )}
      {saveOpen && canSaveAsBlock && (
        <SaveAsBlockDialog
          projectId={projectId as number}
          workflowId={workflowId as number}
          steps={steps}
          initialSelected={usablePicks}
          dirty={dirty}
          onClose={() => setSaveOpen(false)}
          onBlockMade={onBlocksChanged}
          onReplace={(ref, nodes) => {
            const instance = newInstance();
            onStepsChange?.((prev) => withProvenance(prev, ref, instance, nodes));
            setPicked(new Set());
            say(`${nodes.size} ${nodes.size === 1 ? 'step is' : 'steps are'} now marked as part of the block`);
          }}
        />
      )}
    </div>
  );
}

export default function WorkflowCanvas(props: Props) {
  return (
    <ReactFlowProvider>
      <Canvas {...props} />
    </ReactFlowProvider>
  );
}
