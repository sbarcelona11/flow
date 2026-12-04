import { Button } from '@mantine/core';
import { Handle, type NodeProps, Position } from '@xyflow/react';
import { memo } from 'react';

import { useCanvasActions } from './CanvasActions';
import type { StartNode as StartNodeType, StartNodeOutput } from './graph';
import { NODE_WIDTH } from './layout';
import { portChipText, portHandleLook } from './portFamily';
import { PortMenu } from './PortMenu';
import { useRemeasureHandles } from './useRemeasureHandles';
import classes from './WorkflowCanvas.module.css';

const TRIGGER_LABELS: Record<string, string> = {
  schedule: 'Schedule',
  webhook: 'Webhook',
  manual: 'Manual',
};
const NOT_PROVIDED = 'Not provided by any trigger';
const triggerLabel = (kind: string) => TRIGGER_LABELS[kind] ?? kind;

/** The outputs under one heading each, in the order the catalog lists them; keys no trigger provides come last. */
function groupByTriggers(outputs: StartNodeOutput[]): { heading: string; outputs: StartNodeOutput[] }[] {
  const groups = new Map<string, StartNodeOutput[]>();
  for (const output of outputs) {
    const heading = output.missing ? NOT_PROVIDED : output.triggers.map(triggerLabel).join(', ');
    groups.set(heading, [...(groups.get(heading) ?? []), output]);
  }
  return [...groups].map(([heading, list]) => ({ heading, outputs: list }));
}

function StartNodeView({ id, data, selected }: NodeProps<StartNodeType>) {
  const { wiring, retryStart } = useCanvasActions();
  useRemeasureHandles(id, data.outputs.map((output) => output.handle).join('|'));
  return (
    <div className={classes.node} data-kind="start" style={{ width: NODE_WIDTH }}>
      <div className={classes.nodeHead}>
        <span className={classes.kind}>Start</span>
      </div>
      {data.error && (
        <div className={`${classes.nodeSummary} nodrag nopan`}>
          Could not load the trigger outputs. Try again
          <Button size="compact-xs" variant="default" ml="xs" onClick={retryStart}>
            Try again
          </Button>
        </div>
      )}
      {!data.error && data.outputs.length === 0 && (
        <div className={classes.nodeSummary}>Add a trigger to give this flow a start (schedule, webhook…)</div>
      )}
      {groupByTriggers(data.outputs).map(({ heading, outputs }) => (
        <div key={heading} className={classes.ports}>
          <div className={classes.nodeSummary}>{heading}</div>
          {outputs.map((output) => (
            <div key={output.key} className={classes.portRow} data-side="out">
              {output.missing ? (
                <span className={classes.nodeSummary}>{output.title}</span>
              ) : (
                <span
                  role="group"
                  aria-label={`Output ${output.title}, type ${output.type || 'any'}`}
                  className={classes.chip}
                  title={output.type || 'any'}
                >
                  {portChipText(output.title, output.type)}
                </span>
              )}
              <Handle
                type="source"
                position={Position.Right}
                id={output.handle}
                isConnectable={wiring && !output.missing}
                className={classes.portHandle}
                title={output.label}
                data-testid={`handle:start:${output.handle}`}
                aria-hidden
                {...portHandleLook(output.type)}
              />
              {wiring && selected && !output.missing && (
                <PortMenu nodeId={id} handleId={output.handle} label={`Port menu of ${output.title} on Start`} />
              )}
            </div>
          ))}
        </div>
      ))}
    </div>
  );
}

export const StartNodeComponent = memo(StartNodeView);
