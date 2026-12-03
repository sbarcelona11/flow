import { ActionIcon, Button } from '@mantine/core';
import { IconChevronLeft, IconChevronRight, IconSearch } from '@tabler/icons-react';
import { Fragment, useEffect, useId, useState } from 'react';

import type { CompanyBlock, ModuleBlock } from '@/types/generated';

import { BlockLibrary } from '../BlockLibrary';
import { KIND_LABELS } from '../builderDraft';
import type { LibraryEntry } from '../nodeSearch/nodeLibrary';
import { type Blocks, isCompositeBlock } from '../useBlocks';

import classes from './WorkflowCanvas.module.css';

interface Props {
  actionsEnabled: boolean;
  blocks: Blocks;
  onWantBlocks: () => void;
  /** The library the node search offers; blocks are listed by the BlockLibrary section instead. */
  entries: LibraryEntry[];
  onPick: (entry: LibraryEntry) => void;
  onSearch: () => void;
  onAddBlock: (block: ModuleBlock) => void;
  onInstallBlock: (entry: CompanyBlock) => void;
  projectId: number | null;
  /** Inserts a composite block as a group of steps. */
  onAddComposite?: (block: ModuleBlock) => void;
  readOnly: boolean;
}

const label = (entry: LibraryEntry) =>
  entry.pick.kind === 'step' && entry.category !== 'Logic' ? KIND_LABELS[entry.pick.step] : entry.name;

export function CanvasPalette({
  actionsEnabled,
  blocks,
  onWantBlocks,
  entries,
  onPick,
  onSearch,
  onAddBlock,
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

  const sections = [
    {
      id: stepsId,
      heading: 'Steps',
      entries: entries.filter((entry) => entry.pick.kind === 'step' && entry.category !== 'Logic'),
    },
    { id: dataId, heading: 'Data', entries: entries.filter((entry) => entry.category === 'Data') },
    { id: logicId, heading: 'Logic', entries: entries.filter((entry) => entry.category === 'Logic') },
  ];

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
      <Button
        size="compact-xs"
        variant="default"
        fullWidth
        mt={4}
        leftSection={<IconSearch size={12} aria-hidden />}
        onClick={onSearch}
      >
        Search nodes
      </Button>
      {open && (
        <>
          {sections.map(
            (section) =>
              section.entries.length > 0 && (
                <Fragment key={section.heading}>
                  <h3 id={section.id} className={classes.paletteHeading}>
                    {section.heading}
                  </h3>
                  <ul aria-labelledby={section.id} className={classes.paletteList}>
                    {section.entries.map((entry) => (
                      <li key={entry.id}>
                        <button type="button" className={classes.paletteEntry} onClick={() => onPick(entry)}>
                          {label(entry)}
                        </button>
                      </li>
                    ))}
                  </ul>
                </Fragment>
              ),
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
