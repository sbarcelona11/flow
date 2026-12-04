import { useCallback, useState } from 'react';

import { instanceOfNode } from '../composites';
import { typeName } from '../nodeSearch/nodeLibrary';
import type { TypedOrigin } from '../nodeSearch/typedSearch';

import type { HandleType } from './connections';
import { START_NODE_ID } from './graph';
import type { Point } from './layout';

/** The drag a search was opened by: a port, which lists only the nodes that fit it, or a step's plain handle. */
export type DropFrom =
  { kind: 'typed'; origin: TypedOrigin; title: string } | { kind: 'plain'; stepId: number; side: 'out' | 'in' };

/** Where the search is: at a client point (`at` is the flow position under it), centred, or closed. */
export type SearchPlace = { anchor: Point; at: Point; from?: DropFrom } | 'centred' | null;

interface Options {
  editable: boolean;
  screenToFlowPosition: (point: Point) => Point;
  wantSource?: (source: 'company' | 'aixle') => void;
  /** What a drag from this handle offers the typed search, read from the latest draft. */
  originOf: (nodeId: string, handleId: string | null, type: HandleType) => TypedOrigin | null;
  nodeName: (nodeId: string) => string;
}

type PointerEnd =
  { clientX: number; clientY: number } | { changedTouches: ArrayLike<{ clientX: number; clientY: number }> };

const clientPoint = (event: PointerEnd): Point | null => {
  const at = 'changedTouches' in event ? event.changedTouches[0] : event;
  return at ? { x: at.clientX, y: at.clientY } : null;
};

/** Whether a wire was let go over the empty canvas, not over a node, a panel or outside the canvas. */
export function releasedOnPane(event: PointerEnd): boolean {
  const at = clientPoint(event);
  return at !== null && document.elementFromPoint(at.x, at.y)?.classList.contains('react-flow__pane') === true;
}

const portName = ({ handleId, file }: TypedOrigin) =>
  handleId === 'out' ? (file ?? handleId) : handleId.replace(/^(in|out):(ctx:)?/, '');

const titleOf = (origin: TypedOrigin, node: string) =>
  `Connect ${origin.side === 'out' ? 'from' : 'to'} ${node}: ${portName(origin)} (${origin.type ? typeName(origin.type) : 'any'})`;

/** The node search's place, and the drag that opened it when a wire was dropped on the empty canvas. */
export function useDropSearch({ editable, screenToFlowPosition, wantSource, originOf, nodeName }: Options) {
  const [search, setSearch] = useState<SearchPlace>(null);
  if (!editable && search !== null) setSearch(null);

  const openSearch = useCallback(
    (anchor: Point | null, from?: DropFrom, at?: Point) => {
      wantSource?.('company');
      wantSource?.('aixle');
      setSearch(anchor ? { anchor, at: at ?? screenToFlowPosition(anchor), ...(from ? { from } : {}) } : 'centred');
    },
    [wantSource, screenToFlowPosition],
  );
  const closeSearch = useCallback(() => setSearch(null), []);
  const showAll = useCallback(
    () => setSearch((place) => (place && place !== 'centred' ? { anchor: place.anchor, at: place.at } : place)),
    [],
  );

  /** `at` places the new node somewhere other than under the point, as a port's menu does beside its node. */
  const openFromDrop = useCallback(
    (event: PointerEnd, nodeId: string, handle: { type: HandleType; id?: string | null }, at?: Point) => {
      const anchor = clientPoint(event);
      if (!editable || !anchor) return;
      const origin = originOf(nodeId, handle.id ?? null, handle.type);
      if (origin) {
        openSearch(anchor, { kind: 'typed', origin, title: titleOf(origin, nodeName(nodeId)) }, at);
        return;
      }
      const side = handle.id === 'out' || handle.id === 'in' ? handle.id : null;
      if (side && instanceOfNode(nodeId) === null && nodeId !== START_NODE_ID)
        openSearch(anchor, { kind: 'plain', stepId: Number(nodeId), side }, at);
    },
    [editable, originOf, nodeName, openSearch],
  );

  return { search, openSearch, closeSearch, showAll, openFromDrop };
}
