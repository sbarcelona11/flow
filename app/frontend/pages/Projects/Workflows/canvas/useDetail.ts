import { type ReactFlowState, useStore } from '@xyflow/react';
import { type FocusEvent, type PointerEvent, useState } from 'react';

import { useCanvasActions } from './CanvasActions';

const DETAIL_ZOOM = 0.6;

const detailedAt = (state: ReactFlowState) => state.transform[2] >= DETAIL_ZOOM;
const connectingNow = (state: ReactFlowState) => state.connection.inProgress;

/** Whether the canvas is zoomed in far enough for a node's summary and inline settings to be read. */
export function useDetail(): { detailed: boolean } {
  return { detailed: useStore(detailedAt) };
}

/**
 * Whether a node shows its inline fields: on an editable canvas zoomed in far enough, while the node is selected,
 * hovered or holds the focus. `handlers` go on the node's root.
 * Fields push the port rows down, so a hover that starts on a handle, or comes during a wire drag, opens none:
 * the handle would move out from under the pointer before the press or the drop.
 */
export function useInlineFields(selected: boolean | undefined) {
  const { editable } = useCanvasActions();
  const { detailed } = useDetail();
  const connecting = useStore(connectingNow);
  const [hovered, setHovered] = useState(false);
  const [focused, setFocused] = useState(false);
  const allowed = editable && detailed;
  // A field that unmounts while focused (zoomed out, canvas made read-only) never fires blur.
  if (focused && !allowed) setFocused(false);

  const handlers = {
    onPointerOver: (event: PointerEvent<HTMLElement>) => {
      if (!(event.target instanceof Element && event.target.closest('.react-flow__handle'))) setHovered(true);
    },
    onPointerLeave: (event: PointerEvent<HTMLElement>) => {
      setHovered(false);
      if (!event.currentTarget.contains(document.activeElement)) setFocused(false);
    },
    onFocus: () => setFocused(true),
    onBlur: (event: FocusEvent<HTMLElement>) => {
      if (!event.currentTarget.contains(event.relatedTarget)) setFocused(false);
    },
  };
  return { detailed, shown: allowed && (Boolean(selected) || (hovered && !connecting) || focused), handlers };
}
