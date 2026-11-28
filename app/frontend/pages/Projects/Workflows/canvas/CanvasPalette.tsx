import { ActionIcon } from '@mantine/core';
import { IconChevronLeft, IconChevronRight } from '@tabler/icons-react';
import { useEffect, useId, useState } from 'react';

import type { CompanyBlock, ModuleBlock } from '@/types/generated';

import { BlockLibrary } from '../BlockLibrary';
import { KIND_LABELS, type StepKind } from '../builderDraft';
import { type Blocks, isCompositeBlock } from '../useBlocks';

import classes from './WorkflowCanvas.module.css';

interface Props {
  actionsEnabled: boolean;
  blocks: Blocks;
  onWantBlocks: () => void;
  onAdd: (kind: StepKind) => void;
  onAddBlock: (block: ModuleBlock) => void;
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
  onInstallBlock,
  projectId,
  onAddComposite,
  readOnly,
}: Props) {
  const [open, setOpen] = useState(true);
  const stepsId = useId();
  const wantsBlocks = actionsEnabled && !readOnly;

  useEffect(() => {
    if (wantsBlocks) onWantBlocks();
  }, [wantsBlocks, onWantBlocks]);

  if (readOnly) return null;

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
