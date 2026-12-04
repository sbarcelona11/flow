import { type ReactFlowState, useStore } from '@xyflow/react';

const DETAIL_ZOOM = 0.6;

const detailedAt = (state: ReactFlowState) => state.transform[2] >= DETAIL_ZOOM;

/** Whether the canvas is zoomed in far enough for a node's summary and inline settings to be read. */
export function useDetail(): { detailed: boolean } {
  return { detailed: useStore(detailedAt) };
}
