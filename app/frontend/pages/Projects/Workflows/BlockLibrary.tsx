import { Tabs, TextInput } from '@mantine/core';
import { useId, useState } from 'react';

import type { AixleBlock, CompanyBlock, ModuleBlock } from '@/types/generated';

import { EFFECT_LABELS } from 'shared/lib/actionEffects';
import { newCompanyProjectTemplateInstallUpgradePath } from 'shared/routes';

import classes from './BlockLibrary.module.css';
import { aixleAsBlock, librarySections } from './blockSections';
import { type BlockSource, type Blocks, isCompositeBlock } from './useBlocks';

/** The dataTransfer type a dragged library entry carries; its value is the block's key. */
export const BLOCK_DRAG_TYPE = 'application/x-aixle-block';

const DRAG_HINT = 'Drag onto the canvas to add it here, or press Enter to add it.';

type Tab = 'project' | 'company' | 'aixle';
type Status = Blocks['status'];

interface Props {
  blocks: Blocks;
  projectId: number | null;
  onPick: (block: ModuleBlock) => void;
  /** Install the company block's package into the project and add the block. */
  onInstall: (entry: CompanyBlock) => void;
  /** Whether a composite block can be inserted from here. */
  canInsertComposites: boolean;
  /** Entries can be dragged onto the canvas; click and Enter keep working. */
  draggable?: boolean;
}

type Described = Pick<ModuleBlock, 'label' | 'description' | 'effect' | 'version' | 'ports' | 'executor'>;

const portNames = (ports: Record<string, string> | undefined) => Object.keys(ports ?? {}).join(', ') || '—';

function Details({ block, children }: { block: Described; children?: React.ReactNode }) {
  return (
    <div className={classes.detail}>
      {block.description && <span>{block.description}</span>}
      <span>
        {portNames(block.ports.in)} → {portNames(block.ports.out)}
      </span>
      <span>v{block.version}</span>
      {children}
    </div>
  );
}

function Entry({
  block,
  disabled,
  reason,
  onClick,
  extra,
  dragKey,
}: {
  block: Described & { description: string | null };
  disabled: boolean;
  reason: string | null;
  onClick: () => void;
  extra?: React.ReactNode;
  /** The key a drag carries; omitted when the entry cannot be dragged. */
  dragKey?: string;
}) {
  const reasonId = useId();
  const hintId = useId();
  const draggable = dragKey !== undefined && !disabled;
  const describedBy = [reason ? reasonId : null, draggable ? hintId : null].filter(Boolean).join(' ');
  return (
    <li
      className={classes.entry}
      draggable={draggable || undefined}
      onDragStart={
        draggable
          ? (event) => {
              event.dataTransfer.setData(BLOCK_DRAG_TYPE, dragKey);
              event.dataTransfer.effectAllowed = 'copy';
            }
          : undefined
      }
    >
      <button
        type="button"
        className={classes.entryButton}
        disabled={disabled}
        aria-describedby={describedBy || undefined}
        title={block.description ?? undefined}
        onClick={onClick}
      >
        <span>{block.label}</span> {block.executor === 'composite' && <span className={classes.badge}>Group</span>}
        {block.effect && <span className={classes.badge}>{EFFECT_LABELS[block.effect]}</span>}
      </button>
      <Details block={block}>{extra}</Details>
      {draggable && (
        <span id={hintId} className="app-visually-hidden">
          {DRAG_HINT}
        </span>
      )}
      {reason && (
        <div id={reasonId} className={classes.reason}>
          {reason}
        </div>
      )}
    </li>
  );
}

function CompanyEntry({
  entry,
  projectId,
  onInstall,
}: {
  entry: CompanyBlock;
  projectId: number | null;
  onInstall: (entry: CompanyBlock) => void;
}) {
  const reasonId = useId();
  const installed = entry.state === 'installed' || entry.state === 'update_available';
  const upgrade =
    entry.state === 'update_available' && projectId != null && entry.installId != null
      ? newCompanyProjectTemplateInstallUpgradePath(projectId, entry.installId, { version: entry.package.version })
      : null;
  return (
    <li className={classes.entry}>
      <div className={classes.entryHead}>
        <span>{entry.label}</span>
        {entry.effect && <span className={classes.badge}>{EFFECT_LABELS[entry.effect]}</span>}
      </div>
      <Details block={entry}>
        <span>from {entry.package.ref}</span>
        {installed && <span className={classes.badge}>Installed</span>}
        {entry.state === 'revoked' && <span className={classes.badge}>Revoked</span>}
        {upgrade && (
          <a
            href={upgrade}
            target="_blank"
            rel="noopener noreferrer"
            aria-label={`Update available for ${entry.label}`}
          >
            Update available
          </a>
        )}
      </Details>
      {entry.state === 'available' && (
        <button
          type="button"
          className={classes.entryButton}
          disabled={!entry.available}
          aria-label={`Install and add ${entry.label}`}
          aria-describedby={entry.unavailableReason ? reasonId : undefined}
          onClick={() => onInstall(entry)}
        >
          Install and add
        </button>
      )}
      {entry.unavailableReason && (
        <div id={reasonId} className={classes.reason}>
          {entry.unavailableReason}
        </div>
      )}
    </li>
  );
}

function Note({ status, empty, onRetry }: { status: Status; empty: string | null; onRetry: () => void }) {
  if (status === 'error')
    return (
      <p className={classes.note}>
        The blocks could not be loaded.{' '}
        <button type="button" className={classes.retry} onClick={onRetry}>
          Try again
        </button>
      </p>
    );
  if (status !== 'ready') return <p className={classes.note}>Loading blocks…</p>;
  return empty ? <p className={classes.note}>{empty}</p> : null;
}

/** The blocks the builder can add, from the project, the company and Aixle. */
export function BlockLibrary({ blocks, projectId, onPick, onInstall, canInsertComposites, draggable = false }: Props) {
  const [query, setQuery] = useState('');
  const [tab, setTab] = useState<Tab>('project');
  const searching = query.trim() !== '';
  const sections = librarySections(blocks.blocks, blocks.company, blocks.aixle, query);
  const project = sections.project.filter((block) => canInsertComposites || !isCompositeBlock(block));
  const aixle: AixleBlock[] = sections.aixle;
  const noMatch = 'No block matches.';

  const open = (next: string | null) => {
    if (next !== 'project' && next !== 'company' && next !== 'aixle') return;
    setTab(next);
    if (next !== 'project') blocks.wantSource?.(next satisfies BlockSource);
  };

  return (
    <div className={classes.root}>
      <TextInput
        size="xs"
        aria-label="Search blocks"
        placeholder="Search blocks"
        value={query}
        onChange={(event) => setQuery(event.currentTarget.value)}
      />
      <Tabs value={tab} onChange={open} keepMounted={false}>
        <Tabs.List>
          <Tabs.Tab value="project">This project</Tabs.Tab>
          <Tabs.Tab value="company">Your company</Tabs.Tab>
          {canInsertComposites && <Tabs.Tab value="aixle">Aixle</Tabs.Tab>}
        </Tabs.List>

        <Tabs.Panel value="project">
          <Note
            onRetry={() => blocks.retry?.('project')}
            status={blocks.status}
            empty={project.length === 0 ? (searching ? noMatch : 'No blocks in this project yet.') : null}
          />
          <ul className={classes.list}>
            {project.map((block) => (
              <Entry
                key={block.key}
                block={block}
                disabled={!block.available}
                reason={block.unavailableReason}
                onClick={() => onPick(block)}
                dragKey={draggable ? block.key : undefined}
                extra={block.fromPackage && <span>from {block.fromPackage.ref}</span>}
              />
            ))}
          </ul>
        </Tabs.Panel>

        <Tabs.Panel value="company">
          <Note
            onRetry={() => blocks.retry?.('company')}
            status={blocks.companyStatus}
            empty={
              sections.company.length === 0
                ? searching
                  ? noMatch
                  : 'Your company has not shared any blocks yet.'
                : null
            }
          />
          <ul className={classes.list}>
            {sections.company.map((entry) => (
              <CompanyEntry
                key={`${entry.package.ref}#${entry.key}`}
                entry={entry}
                projectId={projectId}
                onInstall={onInstall}
              />
            ))}
          </ul>
          {blocks.companyTruncated && <p className={classes.note}>Only the first 200 company blocks are listed.</p>}
        </Tabs.Panel>

        {canInsertComposites && (
          <Tabs.Panel value="aixle">
            <Note
              onRetry={() => blocks.retry?.('aixle')}
              status={blocks.aixleStatus}
              empty={aixle.length === 0 ? (searching ? noMatch : 'No Aixle blocks match.') : null}
            />
            <ul className={classes.list}>
              {aixle.map((block) => (
                <Entry
                  key={block.key}
                  block={block}
                  disabled={!block.available}
                  reason={block.unavailableReason}
                  onClick={() => onPick(aixleAsBlock(block))}
                  dragKey={draggable ? block.key : undefined}
                />
              ))}
            </ul>
          </Tabs.Panel>
        )}
      </Tabs>
    </div>
  );
}
