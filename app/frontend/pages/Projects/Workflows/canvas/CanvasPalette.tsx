import { ActionIcon } from '@mantine/core';
import { IconChevronLeft, IconChevronRight } from '@tabler/icons-react';
import { useEffect, useId, useState } from 'react';

import type { CompanyBlock, ModuleBlock, Node } from '@/types/generated';

import { BlockLibrary } from '../BlockLibrary';
import { type DataTarget, KIND_LABELS, type StepKind } from '../builderDraft';
import { type Blocks, isCompositeBlock } from '../useBlocks';

import classes from './WorkflowCanvas.module.css';

const RUN_WORKFLOW_NODE = 'step:run_workflow';
const FOR_EACH_NODE = 'step:for_each';

const isDataTarget = (target: string): target is DataTarget =>
  target === 'transform' || target === 'http_request' || target === 'condition';

interface Props {
  actionsEnabled: boolean;
  blocks: Blocks;
  onWantBlocks: () => void;
  onAdd: (kind: StepKind) => void;
  onAddBlock: (block: ModuleBlock) => void;
  /** The nodes of the contract; the Data ones get their own section. */
  dataNodes: Node[];
  /** Logic nodes belong to the `workflow_control_nodes` flag, which the contract does not apply. */
  logicEnabled?: boolean;
  onAddData: (target: DataTarget) => void;
  onAddForEach: () => void;
  onInstallBlock: (entry: CompanyBlock) => void;
  projectId: number | null;
  /** Inserts a composite block as a group of steps. */
  onAddComposite?: (block: ModuleBlock) => void;
  readOnly: boolean;
}

export function CanvasPalette({
  actionsEnabled,
  blocks,
  onWantBlocks,
  onAdd,
  onAddBlock,
  dataNodes,
  logicEnabled = false,
  onAddData,
  onAddForEach,
  onInstallBlock,
  projectId,
  onAddComposite,
  readOnly,
}: Props) {
  const [open, setOpen] = useState(true);
  const stepsId = useId();
  const dataId = useId();
  const logicId = useId();
  const wantsBlocks = actionsEnabled && !readOnly;

  useEffect(() => {
    if (wantsBlocks) onWantBlocks();
  }, [wantsBlocks, onWantBlocks]);

  if (readOnly) return null;

  const data = actionsEnabled
    ? dataNodes.filter((node) => node.category === 'Data' && isDataTarget(node.id.replace(/^action:/, '')))
    : [];

  const logic =
    actionsEnabled && logicEnabled
      ? dataNodes.filter(
          (node) =>
            node.category === 'Logic' &&
            (node.id === RUN_WORKFLOW_NODE ||
              node.id === FOR_EACH_NODE ||
              isDataTarget(node.id.replace(/^action:/, ''))),
        )
      : [];

  const kinds: StepKind[] = actionsEnabled ? ['agent', 'approval', 'wait', 'action'] : ['agent', 'approval', 'wait'];

  return (
    <div className={`${classes.palette} nopan nodrag nowheel`} data-block-palette>
      <ActionIcon
        size="sm"
        variant="subtle"
        aria-expanded={open}
        aria-label={open ? 'Hide palette' : 'Show palette'}
        onClick={() => setOpen((was) => !was)}
      >
        {open ? <IconChevronLeft size={14} aria-hidden /> : <IconChevronRight size={14} aria-hidden />}
      </ActionIcon>
      {open && (
        <>
          <h3 id={stepsId} className={classes.paletteHeading}>
            Steps
          </h3>
          <ul aria-labelledby={stepsId} className={classes.paletteList}>
            {kinds.map((kind) => (
              <li key={kind}>
                <button type="button" className={classes.paletteEntry} onClick={() => onAdd(kind)}>
                  {KIND_LABELS[kind]}
                </button>
              </li>
            ))}
          </ul>
          {data.length > 0 && (
            <>
              <h3 id={dataId} className={classes.paletteHeading}>
                Data
              </h3>
              <ul aria-labelledby={dataId} className={classes.paletteList}>
                {data.map((node) => (
                  <li key={node.id}>
                    <button
                      type="button"
                      className={classes.paletteEntry}
                      onClick={() => onAddData(node.id.replace(/^action:/, '') as DataTarget)}
                    >
                      {node.name}
                    </button>
                  </li>
                ))}
              </ul>
            </>
          )}
          {logic.length > 0 && (
            <>
              <h3 id={logicId} className={classes.paletteHeading}>
                Logic
              </h3>
              <ul aria-labelledby={logicId} className={classes.paletteList}>
                {logic.map((node) => (
                  <li key={node.id}>
                    <button
                      type="button"
                      className={classes.paletteEntry}
                      onClick={() => {
                        if (node.id === RUN_WORKFLOW_NODE) onAdd('run_workflow');
                        else if (node.id === FOR_EACH_NODE) onAddForEach();
                        else onAddData(node.id.replace(/^action:/, '') as DataTarget);
                      }}
                    >
                      {node.name}
                    </button>
                  </li>
                ))}
              </ul>
            </>
          )}
          {actionsEnabled && (
            <>
              <h3 className={classes.paletteHeading}>Blocks</h3>
              <BlockLibrary
                blocks={blocks}
                projectId={projectId}
                canInsertComposites={onAddComposite !== undefined}
                draggable
                onInstall={onInstallBlock}
                onPick={(block) => (isCompositeBlock(block) ? onAddComposite?.(block) : onAddBlock(block))}
              />
            </>
          )}
        </>
      )}
    </div>
  );
}
