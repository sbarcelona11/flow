import type { Connection } from '@xyflow/react';

import type { Step } from '@/types/generated';

import { groupNodeId, membersOf } from '../composites';
import type { TypedOrigin } from '../nodeSearch/typedSearch';
import { type PortSource, producerRef } from '../portBindings';

import { START_HANDLE } from './connections';
import type { Made } from './useConnectionQueue';

const nodeOf = (made: Made) => (made.kind === 'step' ? String(made.stepId) : groupNodeId(made.instance));

/** The connection between a dragged port and `port` of the node its pick made, oriented out to in. */
export function typedLink(origin: TypedOrigin, port: string, made: Made): Connection {
  const node = nodeOf(made);
  return origin.side === 'out'
    ? { source: origin.nodeId, sourceHandle: origin.handleId, target: node, targetHandle: `in:${port}` }
    : { source: node, sourceHandle: `out:${port}`, target: origin.nodeId, targetHandle: origin.handleId };
}

/** The source a new group's `port` is inserted with when it is fed from the dragged out port. */
export function typedPreset(origin: TypedOrigin, port: string): Record<string, PortSource> | undefined {
  if (origin.side !== 'out') return undefined;
  if (origin.fromStart) {
    const key = START_HANDLE.exec(origin.handleId)?.[1];
    return key ? { [port]: { context: key } } : undefined;
  }
  if (origin.producer === undefined || !origin.file) return undefined;
  return { [port]: { output: { step: producerRef(origin.producer), file: origin.file } } };
}

/** "Runs after" links that make `stepId` wait for what a pick made: the step, or each last step of the group. */
export function runAfterLinks(steps: Step[], made: Made, stepId: number): Connection[] {
  const members = made.kind === 'group' ? membersOf(steps, made.instance) : [];
  const ends =
    made.kind === 'step'
      ? [made.stepId]
      : members.filter((m) => !members.some((other) => other.dependsOnStepIds.includes(m.id))).map((m) => m.id);
  return ends.map((id) => ({ source: String(id), sourceHandle: 'out', target: String(stepId), targetHandle: 'in' }));
}
