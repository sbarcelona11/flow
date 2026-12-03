export interface NodePicks {
  recents: string[];
  favourites: string[];
}

const RECENTS = 8;

const empty = (): NodePicks => ({ recents: [], favourites: [] });

/** Picks localStorage refused to save, kept for the life of the page. */
const unsaved = new Map<string, NodePicks>();

const keyFor = (userId: number | null, projectId: number | null) =>
  userId == null || projectId == null ? null : `aixle.nodes.${userId}.${projectId}`;

const ids = (value: unknown): string[] =>
  Array.isArray(value) ? value.filter((id): id is string => typeof id === 'string') : [];

function load(key: string): NodePicks {
  const kept = unsaved.get(key);
  if (kept) return { recents: [...kept.recents], favourites: [...kept.favourites] };
  try {
    const stored: unknown = JSON.parse(localStorage.getItem(key) ?? 'null');
    const { recents, favourites } = (stored ?? {}) as Record<string, unknown>;
    return { recents: ids(recents), favourites: ids(favourites) };
  } catch {
    return empty();
  }
}

function save(key: string, picks: NodePicks) {
  try {
    localStorage.setItem(key, JSON.stringify(picks));
    unsaved.delete(key);
  } catch {
    unsaved.set(key, picks);
  }
}

export function readPicks(userId: number | null, projectId: number | null, known: Set<string>): NodePicks {
  const key = keyFor(userId, projectId);
  if (key === null) return empty();
  const { recents, favourites } = load(key);
  return { recents: recents.filter((id) => known.has(id)), favourites: favourites.filter((id) => known.has(id)) };
}

export function recordPick(userId: number | null, projectId: number | null, id: string): void {
  const key = keyFor(userId, projectId);
  if (key === null) return;
  const picks = load(key);
  save(key, { ...picks, recents: [id, ...picks.recents.filter((recent) => recent !== id)].slice(0, RECENTS) });
}

export function toggleFavourite(userId: number | null, projectId: number | null, id: string): NodePicks {
  const key = keyFor(userId, projectId);
  if (key === null) return empty();
  const picks = load(key);
  const favourites = picks.favourites.includes(id)
    ? picks.favourites.filter((favourite) => favourite !== id)
    : [...picks.favourites, id];
  const next = { ...picks, favourites };
  save(key, next);
  return next;
}
