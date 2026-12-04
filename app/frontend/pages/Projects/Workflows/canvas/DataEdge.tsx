import { IconX } from '@tabler/icons-react';
import { BaseEdge, EdgeLabelRenderer, type EdgeProps, getBezierPath } from '@xyflow/react';
import type { CSSProperties } from 'react';

import { useCanvasActions } from './CanvasActions';
import type { PortFamily } from './portFamily';
import classes from './WorkflowCanvas.module.css';

/** A bound block port. A type mismatch is written on the edge, not only drawn red and dashed. */
export function DataEdge({
  id,
  sourceX,
  sourceY,
  targetX,
  targetY,
  sourcePosition,
  targetPosition,
  selected,
  markerEnd,
  data,
}: EdgeProps) {
  const { editable, removeEdge } = useCanvasActions();
  const [path, labelX, labelY] = getBezierPath({ sourceX, sourceY, targetX, targetY, sourcePosition, targetPosition });
  const { label, invalid, family } = (data ?? {}) as { label?: string; invalid?: boolean; family?: PortFamily };
  const removable = editable && selected;

  return (
    <>
      <BaseEdge
        id={id}
        path={path}
        markerEnd={markerEnd}
        // As a variable, not `stroke`: React Flow's selected and focus styles set `stroke` and must still win.
        style={family && !invalid ? ({ '--xy-edge-stroke': `var(--app-port-${family})` } as CSSProperties) : undefined}
      />
      {(invalid || removable) && (
        <EdgeLabelRenderer>
          <div
            className="nodrag nopan"
            style={{
              position: 'absolute',
              display: 'flex',
              flexDirection: 'column',
              alignItems: 'center',
              gap: 4,
              transform: `translate(-50%, -50%) translate(${labelX}px, ${labelY}px)`,
            }}
          >
            {invalid && <span className={classes.edgeLabel}>Type mismatch</span>}
            {removable && (
              <button
                type="button"
                className={classes.edgeButtonInline}
                aria-label={`Remove binding: ${label ?? 'data'}`}
                onClick={() => removeEdge(id)}
              >
                <IconX size={12} aria-hidden />
                Remove binding
              </button>
            )}
          </div>
        </EdgeLabelRenderer>
      )}
    </>
  );
}
