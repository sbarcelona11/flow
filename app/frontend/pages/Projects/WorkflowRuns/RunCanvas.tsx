import { Loader } from '@mantine/core';
import { lazy, Suspense, useEffect, useMemo, useState } from 'react';

import type { Step } from '@/types/generated';
import type WorkflowRun from 'types/generated/WorkflowRun';
import type WorkflowRunAsset from 'types/generated/WorkflowRunAsset';

import { withAixle } from '../Workflows/blockSections';
import { buildOverlay, createOverlayStore } from '../Workflows/canvas/runOverlay';
import { StaleRunBanner } from '../Workflows/canvas/RunPicker';
import { useCanvasAnnouncer } from '../Workflows/canvas/useCanvasAnnouncer';
import { useBlocks } from '../Workflows/useBlocks';
import { useNodes } from '../Workflows/useNodes';

import classes from './ShowPage.module.css';

const WorkflowCanvas = lazy(() => import('../Workflows/canvas/WorkflowCanvas'));

export interface RunCanvasProps {
  steps: Step[];
  workflowId: number;
  /** Whether the run launched its workflow's current version; null when no launch recorded a version. */
  ranCurrentVersion: boolean | null;
}

const noop = () => {};

/** The run's workflow as it is now, read-only, with the run's state and outputs on each step. */
export function RunCanvas({
  projectId,
  run,
  assets,
  canvas,
  live,
}: {
  projectId: number;
  run: WorkflowRun;
  assets: WorkflowRunAsset[];
  canvas: RunCanvasProps | undefined;
  live: boolean;
}) {
  const steps = useMemo(() => [...(canvas?.steps ?? [])].sort((a, b) => a.position - b.position), [canvas?.steps]);
  const usesBlocks = steps.some((s) => s.kindConfig.block || s.composite);
  const blocks = useBlocks(projectId, usesBlocks);
  const { nodes } = useNodes(projectId, usesBlocks);
  const groupsFromAixle = steps.some((s) => s.composite?.ref.startsWith('aixle/'));
  const { wantSource } = blocks;
  useEffect(() => {
    if (groupsFromAixle) wantSource?.('aixle');
  }, [groupsFromAixle, wantSource]);
  const known = useMemo(() => withAixle(blocks.blocks, blocks.aixle), [blocks.blocks, blocks.aixle]);

  const { message: announcement, announce } = useCanvasAnnouncer();
  const [overlayStore] = useState(createOverlayStore);
  const overlay = useMemo(() => {
    if (!canvas) return null;
    return buildOverlay({
      runId: run.id,
      live,
      stepRuns: run.stepRuns.map((stepRun, index) => ({
        id: stepRun.id,
        stepId: stepRun.stepId,
        stepName: stepRun.stepName ?? `Step ${stepRun.stepPosition ?? index + 1}`,
        state: stepRun.state,
        errorMessage: stepRun.errorMessage,
        awaitedReviewers: stepRun.awaitedReviewers ?? [],
        startedAt: stepRun.startedAt,
        completedAt: stepRun.completedAt,
      })),
      assets,
      drawnStepIds: new Set(canvas.steps.map((s) => s.id)),
      stale: canvas.ranCurrentVersion === false,
    });
  }, [canvas, run.id, run.stepRuns, assets, live]);
  useEffect(() => {
    overlayStore.set(overlay);
  }, [overlayStore, overlay]);

  const loading = <Loader size="sm" m="md" role="status" aria-label="Loading the canvas" />;
  if (!canvas) return loading;

  return (
    <div className={classes.canvasPane}>
      <Suspense fallback={loading}>
        <WorkflowCanvas
          steps={steps}
          issues={[]}
          blocks={known}
          blocksStatus={blocks.status}
          dataNodes={nodes}
          selection={null}
          readOnly
          onSelect={noop}
          announce={announce}
          projectId={projectId}
          workflowId={canvas.workflowId}
          overlayStore={overlayStore}
          staleBanner={
            overlay && (overlay.stale || overlay.gone.length > 0) ? (
              <StaleRunBanner gone={overlay.gone} earlierVersion={canvas.ranCurrentVersion === false} />
            ) : undefined
          }
        />
      </Suspense>
      <div role="status" aria-live="polite" className="app-visually-hidden">
        {announcement}
      </div>
    </div>
  );
}
