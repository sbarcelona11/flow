import { Button } from '@mantine/core';
import { IconLock } from '@tabler/icons-react';
import type { NodeProps } from '@xyflow/react';
import { type KeyboardEvent, type MouseEvent, memo } from 'react';

import { plainLine } from 'shared/resources/connectors/reviewText';

import { useCanvasActions } from './CanvasActions';
import type { LoopFrameNode as LoopFrameNodeType, LoopFrameData } from './graph';
import { layoutBody } from './loopBody';
import classes from './WorkflowCanvas.module.css';

const keepKeys = (event: KeyboardEvent<HTMLElement>) => event.stopPropagation();
const keepClicks = (event: MouseEvent<HTMLElement>) => event.stopPropagation();

interface CardProps {
  loopName: string;
  status: LoopFrameData['status'];
  body: LoopFrameData['body'];
  retry: () => void;
}

/** The body of a loop, locked: its steps by name with their edges, a way to open it, and nothing to change. */
export function LoopFrameCard({ loopName, status, body, retry }: CardProps) {
  if (status !== 'ready' || !body)
    return (
      <div className={classes.loopFrame}>
        <div className={classes.loopFrameHead}>
          <IconLock size={14} aria-hidden />
          <span className={classes.nodeName}>{`Body of ${plainLine(loopName, 60)}`}</span>
        </div>
        {status === 'loading' && (
          <div role="status" className={classes.nodeSummary}>
            Loading the body
          </div>
        )}
        {status === 'failed' && (
          <div className={`${classes.nodeSummary} nodrag nopan`} onKeyDown={keepKeys} onClick={keepClicks}>
            <div role="alert">The body could not be loaded.</div>
            <Button size="compact-xs" variant="light" mt={4} onClick={retry}>
              Try again
            </Button>
          </div>
        )}
      </div>
    );

  if (!body.available)
    return (
      <div className={classes.loopFrame}>
        <div className={classes.loopFrameHead}>
          <IconLock size={14} aria-hidden />
          <span className={classes.nodeName}>{`Body of ${plainLine(loopName, 60)}`}</span>
        </div>
        <div className={classes.nodeSummary}>Body unavailable</div>
        <div className={classes.nodeSummary}>It was archived, or you cannot see it.</div>
      </div>
    );

  const { boxes, edges, box, size } = layoutBody(body.steps);
  const steps = new Map(body.steps.map((step) => [step.key, step]));
  return (
    <div className={classes.loopFrame}>
      <div className={classes.loopFrameHead}>
        <IconLock size={14} aria-hidden />
        <span className={classes.nodeName}>{plainLine(body.name ?? `Body of ${loopName}`, 80)}</span>
        <span className={classes.count}>read only</span>
        {body.editPath && (
          <a
            className={`${classes.groupButton} nodrag nopan`}
            href={body.editPath}
            onKeyDown={keepKeys}
            onClick={keepClicks}
          >
            Open body
          </a>
        )}
      </div>
      <div className={classes.loopBody} style={{ width: size.width, height: size.height }}>
        <svg width={size.width} height={size.height} aria-hidden className={classes.loopEdges}>
          {edges.map((edge) => (
            <line key={`${edge.from}->${edge.to}`} x1={edge.x1} y1={edge.y1} x2={edge.x2} y2={edge.y2} />
          ))}
        </svg>
        <ul aria-label="Steps of the body" className={classes.loopSteps}>
          {boxes.map((placed) => {
            const step = steps.get(placed.key);
            return (
              <li
                key={placed.key}
                className={classes.loopStep}
                style={{ left: placed.x, top: placed.y, width: box.width, height: box.height }}
              >
                <span className={classes.loopStepName}>{plainLine(step?.name ?? '', 60)}</span>
                <span className="app-visually-hidden">, </span>
                <span className={classes.loopStepKind}>{step?.kind}</span>
              </li>
            );
          })}
        </ul>
      </div>
    </div>
  );
}

function LoopFrameView({ data }: NodeProps<LoopFrameNodeType>) {
  const { retryLoopBody } = useCanvasActions();
  return <LoopFrameCard loopName={data.loopName} status={data.status} body={data.body} retry={retryLoopBody} />;
}

export const LoopFrameNodeComponent = memo(LoopFrameView);
