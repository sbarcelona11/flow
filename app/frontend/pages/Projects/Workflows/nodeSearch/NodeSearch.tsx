import { ActionIcon, Badge, Paper, SegmentedControl, Text, TextInput } from '@mantine/core';
import { IconSearch, IconStar, IconStarFilled } from '@tabler/icons-react';
import { type KeyboardEvent, type ReactNode, useEffect, useId, useMemo, useRef, useState } from 'react';

import { EFFECT_LABELS } from 'shared/lib/actionEffects';

import { useCanvasAnnouncer } from '../canvas/useCanvasAnnouncer';

import {
  filterEntries,
  groupByCategory,
  type LibraryEntry,
  type OriginFilter,
  originsPresent,
  typeName,
} from './nodeLibrary';
import { readPicks, recordPick, toggleFavourite } from './nodePicks';
import classes from './NodeSearch.module.css';

interface NodeSearchProps {
  opened: boolean;
  /** Client coordinates; null centres the search in its host. */
  anchor: { x: number; y: number } | null;
  entries: LibraryEntry[];
  /** The contract came back empty while the nodes are enabled. */
  contractFailed: boolean;
  userId: number | null;
  projectId: number | null;
  onPick: (entry: LibraryEntry) => void;
  onClose: () => void;
  /** False leaves focus to the host after a pick; Escape still returns it to the opener. */
  restoreFocus?: boolean;
}

const ORIGIN_LABELS: Record<OriginFilter, string> = {
  all: 'All',
  project: 'Project',
  company: 'Company',
  aixle: 'Aixle',
};

const originLabel = (origin: LibraryEntry['origin']) =>
  origin === 'core' || origin === 'builtin' ? ORIGIN_LABELS.aixle : ORIGIN_LABELS[origin];

const PANEL_WIDTH = 560;
const PANEL_HEIGHT = 420;
const EDGE = 8;

const placement = (anchor: { x: number; y: number }) => ({
  left: Math.max(EDGE, Math.min(anchor.x, window.innerWidth - PANEL_WIDTH - EDGE)),
  top: Math.max(EDGE, Math.min(anchor.y, window.innerHeight - PANEL_HEIGHT - EDGE)),
});

interface Section {
  label: string;
  entries: LibraryEntry[];
}

interface Row {
  section: string;
  entry: LibraryEntry;
}

export function NodeSearch(props: NodeSearchProps) {
  return props.opened ? <SearchPanel {...props} /> : null;
}

function SearchPanel({
  anchor,
  entries,
  contractFailed,
  userId,
  projectId,
  onPick,
  onClose,
  restoreFocus = true,
}: NodeSearchProps) {
  const [query, setQuery] = useState('');
  const [origin, setOrigin] = useState<OriginFilter>('all');
  const [activeKey, setActiveKey] = useState<{ section: string; id: string } | null>(null);
  const [picks, setPicks] = useState(() => readPicks(userId, projectId, new Set(entries.map((entry) => entry.id))));
  const inputRef = useRef<HTMLInputElement>(null);
  const { message, announce } = useCanvasAnnouncer();
  const baseId = useId();
  const listId = `${baseId}-list`;
  const canFavourite = userId != null && projectId != null;
  const returnFocus = useRef(true);

  useEffect(() => {
    const opener = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    inputRef.current?.focus();
    return () => {
      if (returnFocus.current) opener?.focus();
    };
  }, []);

  const filtered = useMemo(() => filterEntries(entries, query, origin), [entries, query, origin]);

  const sections = useMemo((): Section[] => {
    const categories = groupByCategory(filtered).map(({ category, entries: inside }) => ({
      label: category,
      entries: inside,
    }));
    if (query.trim() !== '') return categories;
    const byId = new Map(filtered.map((entry) => [entry.id, entry]));
    const listed = (ids: string[]) => ids.flatMap((id) => byId.get(id) ?? []);
    return [
      { label: 'Favourites', entries: listed(picks.favourites) },
      { label: 'Recent', entries: listed(picks.recents) },
      ...categories,
    ].filter((section) => section.entries.length > 0);
  }, [filtered, query, picks]);

  const rows: Row[] = sections.flatMap((section) =>
    section.entries.map((entry) => ({ section: section.label, entry })),
  );
  const active = rows.length === 0 ? null : Math.max(0, activeRowIndex(rows, activeKey));
  const activeEntry = active === null ? null : rows[active].entry;
  const optionId = (index: number) => `${baseId}-option-${index}`;
  const activeId = active === null ? null : optionId(active);

  const count = filtered.length;
  useEffect(() => {
    announce(`${count} ${count === 1 ? 'node' : 'nodes'}`);
  }, [announce, count, query, origin]);

  useEffect(() => {
    if (activeId) document.getElementById(activeId)?.scrollIntoView({ block: 'nearest' });
  }, [activeId]);

  const pick = (entry: LibraryEntry) => {
    if (entry.unavailableReason) return;
    returnFocus.current = restoreFocus;
    recordPick(userId, projectId, entry.id);
    onPick(entry);
    onClose();
  };

  const activate = (row: Row) => setActiveKey({ section: row.section, id: row.entry.id });
  const move = (index: number) => activate(rows[Math.max(0, Math.min(index, rows.length - 1))]);
  const favourite = (entry: LibraryEntry) => {
    if (active !== null) activate(rows[active]);
    setPicks(toggleFavourite(userId, projectId, entry.id));
  };

  const onInputKeyDown = (event: KeyboardEvent<HTMLInputElement>) => {
    const keys: Record<string, () => void> = {
      ArrowDown: () => move((active ?? -1) + 1),
      ArrowUp: () => move((active ?? 0) - 1),
      Home: () => move(0),
      End: () => move(rows.length - 1),
      Enter: () => activeEntry && pick(activeEntry),
    };
    const handle = keys[event.key];
    if (!handle || rows.length === 0) return;
    event.preventDefault();
    handle();
  };

  const onPanelKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    event.stopPropagation();
    onClose();
  };

  const origins = originsPresent(entries);
  let index = -1;

  return (
    <Paper
      shadow="md"
      withBorder
      className={anchor ? classes.panel : `${classes.panel} ${classes.centred}`}
      style={anchor ? placement(anchor) : undefined}
      onKeyDown={onPanelKeyDown}
    >
      <div className={classes.search}>
        <SegmentedControl
          size="xs"
          aria-label="Origin"
          value={origin}
          onChange={(value) => {
            setOrigin(value as OriginFilter);
            setActiveKey(null);
          }}
          data={origins.map((value) => ({ value, label: ORIGIN_LABELS[value] }))}
        />
        <TextInput
          ref={inputRef}
          size="xs"
          leftSection={<IconSearch size={14} />}
          placeholder="Search nodes"
          role="combobox"
          aria-label="Search nodes"
          aria-autocomplete="list"
          aria-expanded={rows.length > 0}
          aria-controls={rows.length > 0 ? listId : undefined}
          aria-activedescendant={activeId ?? undefined}
          description={contractFailed ? 'Some nodes could not be loaded.' : undefined}
          inputWrapperOrder={['input', 'description']}
          autoComplete="off"
          value={query}
          onChange={(event) => {
            setQuery(event.currentTarget.value);
            setActiveKey(null);
          }}
          onKeyDown={onInputKeyDown}
        />
        <div role="status" aria-live="polite" className="app-visually-hidden">
          {message}
        </div>
        {rows.length > 0 && (
          <div id={listId} role="listbox" aria-label="Nodes" className={classes.listbox}>
            {sections.map((section) => {
              const labelId = `${baseId}-${section.label}`;
              return (
                <div key={section.label} role="group" aria-labelledby={labelId}>
                  <div id={labelId} role="presentation" className={classes.groupLabel}>
                    {section.label}
                  </div>
                  {section.entries.map((entry) => {
                    index += 1;
                    const rowIndex = index;
                    const id = optionId(rowIndex);
                    const row = { section: section.label, entry };
                    const described = [
                      `${id}-category`,
                      entry.effect && `${id}-effect`,
                      entry.portSummary && `${id}-ports`,
                      entry.unavailableReason && `${id}-reason`,
                    ].filter(Boolean);
                    return (
                      <div key={entry.id} role="presentation" className={classes.row}>
                        <div
                          id={id}
                          role="option"
                          aria-selected={rowIndex === active}
                          aria-disabled={entry.unavailableReason ? true : undefined}
                          aria-labelledby={`${id}-name`}
                          aria-describedby={described.join(' ')}
                          className={classes.option}
                          onMouseDown={(event) => event.preventDefault()}
                          onMouseEnter={() => activate(row)}
                          onClick={() => pick(entry)}
                        >
                          <span id={`${id}-name`} className={classes.name}>
                            {entry.name}
                          </span>
                          <span className={classes.meta}>
                            <span id={`${id}-category`}>{entry.category}</span>
                            {entry.effect && (
                              <Badge id={`${id}-effect`} size="xs" variant="light" color="gray">
                                {EFFECT_LABELS[entry.effect]}
                              </Badge>
                            )}
                            {entry.portSummary && <span id={`${id}-ports`}>{entry.portSummary}</span>}
                          </span>
                          {entry.unavailableReason && (
                            <Text id={`${id}-reason`} size="xs" c="dimmed">
                              {entry.unavailableReason}
                            </Text>
                          )}
                        </div>
                        {canFavourite && (
                          <FavouriteStar
                            entry={entry}
                            on={picks.favourites.includes(entry.id)}
                            onToggle={() => favourite(entry)}
                            mouseOnly
                          />
                        )}
                      </div>
                    );
                  })}
                </div>
              );
            })}
          </div>
        )}
        {rows.length === 0 && (
          <Text size="xs" c="dimmed">
            No nodes match.
          </Text>
        )}
      </div>
      {activeEntry && (
        <NodeCard
          entry={activeEntry}
          star={
            canFavourite && (
              <FavouriteStar
                entry={activeEntry}
                on={picks.favourites.includes(activeEntry.id)}
                onToggle={() => favourite(activeEntry)}
              />
            )
          }
        />
      )}
    </Paper>
  );
}

/** The active row by section and id; the same entry in another section when its row has gone; -1 for none. */
function activeRowIndex(rows: Row[], key: { section: string; id: string } | null) {
  if (key === null) return -1;
  const exact = rows.findIndex((row) => row.section === key.section && row.entry.id === key.id);
  return exact !== -1 ? exact : rows.findIndex((row) => row.entry.id === key.id);
}

/** Row stars are for the mouse only: a listbox may hold only options, and the node card's star is the keyboard path. */
function FavouriteStar({
  entry,
  on,
  onToggle,
  mouseOnly = false,
}: {
  entry: LibraryEntry;
  on: boolean;
  onToggle: () => void;
  mouseOnly?: boolean;
}) {
  return (
    <ActionIcon
      variant="subtle"
      color="gray"
      size="sm"
      aria-label={`Favourite ${entry.name}`}
      aria-pressed={on}
      aria-hidden={mouseOnly || undefined}
      tabIndex={mouseOnly ? -1 : undefined}
      onMouseDown={mouseOnly ? (event) => event.preventDefault() : undefined}
      onClick={onToggle}
    >
      {on ? <IconStarFilled size={14} /> : <IconStar size={14} />}
    </ActionIcon>
  );
}

function NodeCard({ entry, star }: { entry: LibraryEntry; star: ReactNode }) {
  const headingId = useId();
  const ports = (side: Record<string, string>) =>
    Object.entries(side).map(([name, type]) => <li key={name}>{`${name}: ${typeName(type)}`}</li>);
  const inPorts = ports(entry.inPorts);
  const outPorts = ports(entry.outPorts);

  return (
    <section aria-labelledby={headingId} className={classes.card}>
      <div className={classes.cardHeading}>
        <Text id={headingId} component="h3" fw={600} size="sm" m={0}>
          {entry.name}
        </Text>
        {star}
      </div>
      <Text size="xs">{entry.category}</Text>
      <Text size="xs">{originLabel(entry.origin)}</Text>
      {entry.effect && (
        <Badge size="xs" variant="light" color="gray">
          {EFFECT_LABELS[entry.effect]}
        </Badge>
      )}
      {entry.unavailableReason && (
        <Text size="xs" c="dimmed">
          {entry.unavailableReason}
        </Text>
      )}
      {inPorts.length > 0 && (
        <div>
          <Text size="xs" fw={600}>
            In
          </Text>
          <ul className={classes.cardList}>{inPorts}</ul>
        </div>
      )}
      {outPorts.length > 0 && (
        <div>
          <Text size="xs" fw={600}>
            Out
          </Text>
          <ul className={classes.cardList}>{outPorts}</ul>
        </div>
      )}
      {entry.settingNames.length > 0 && (
        <div>
          <Text size="xs" fw={600}>
            Settings
          </Text>
          <Text size="xs">{entry.settingNames.join(', ')}</Text>
        </div>
      )}
    </section>
  );
}
