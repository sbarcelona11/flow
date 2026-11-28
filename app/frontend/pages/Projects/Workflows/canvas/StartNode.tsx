import { Handle, type NodeProps, Position } from '@xyflow/react';
import { memo } from 'react';

import { useCanvasActions } from './CanvasActions';
import type { StartNode as StartNodeType, StartNodeOutput } from './graph';
import { NODE_WIDTH } from './layout';
import classes from './WorkflowCanvas.module.css';

const TRIGGER_LABELS: Record<string, string> = { schedule: 'Schedule', webhook: 'Webhook' };
const triggerLabel = (kind: string) => TRIGGER_LABELS[kind] ?? kind;

/** The outputs under one heading each, in the order the catalog lists them. */
function groupByTriggers(outputs: StartNodeOutput[]): { heading: string; outputs: StartNodeOutput[] }[] {
  const groups = new Map<string, StartNodeOutput[]>();
  for (const output of outputs) {
    const heading = output.triggers.map(triggerLabel).join(', ');
    groups.set(heading, [...(groups.get(heading) ?? []), output]);
  }
  return [...groups].map(([heading, list]) => ({ heading, outputs: list }));
}

function StartNodeView({ data }: NodeProps<StartNodeType>) {
  const { wiring } = useCanvasActions();
  return (
    <div className={classes.node} data-kind="start" style={{ width: NODE_WIDTH }}>
      <div className={classes.nodeHead}>
        <span className={classes.kind}>Start</span>
      </div>
      {data.outputs.length === 0 ? (
        <div className={classes.nodeSummary}>Add a trigger to give this flow a start (schedule, webhook…)</div>
      ) : (
        groupByTriggers(data.outputs).map(({ heading, outputs }) => (
          <div key={heading} className={classes.ports}>
            <div className={classes.nodeSummary}>{heading}</div>
            {outputs.map((output) => (
              <div key={output.key} className={classes.portRow} data-side="out">
                <span className={classes.nodeSummary}>{output.title}</span>
                <span className={classes.chip}>{output.type ?? 'any'}</span>
                <Handle
                  type="source"
                  position={Position.Right}
                  id={output.handle}
                  isConnectable={wiring}
                  className={classes.portHandle}
                  title={output.label}
                  data-testid={`handle:start:${output.handle}`}
                  aria-hidden
                />
              </div>
            ))}
          </div>
        ))
      )}
    </div>
  );
}

export const StartNodeComponent = memo(StartNodeView);
