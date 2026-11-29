import { useUpdateNodeInternals } from '@xyflow/react';
import { useEffect, useRef } from 'react';

/** React Flow re-reads a node's handle positions only when the node resizes; call this when the handles change without a resize. */
export function useRemeasureHandles(id: string, handleKey: string) {
  const updateNodeInternals = useUpdateNodeInternals();
  const previous = useRef(handleKey);
  useEffect(() => {
    if (previous.current === handleKey) return;
    previous.current = handleKey;
    updateNodeInternals(id);
  }, [id, handleKey, updateNodeInternals]);
}
