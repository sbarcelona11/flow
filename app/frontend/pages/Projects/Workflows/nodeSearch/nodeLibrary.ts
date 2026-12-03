import type { CompanyBlock, ModuleBlock, Node } from '@/types/generated';

import { isListedBlock } from '../blockSections';
import type { DataTarget, StepKind } from '../builderDraft';
import { isCompositeBlock } from '../useBlocks';

export type OriginFilter = 'all' | 'project' | 'company' | 'aixle';

export type LibraryPick =
  | { kind: 'step'; step: StepKind }
  | { kind: 'data'; target: DataTarget }
  | { kind: 'for_each' }
  | { kind: 'block'; key: string }
  | { kind: 'install'; entry: CompanyBlock };

export interface LibraryEntry {
  /** The contract id, or `company:<key>` for a company block the project has not installed. */
  id: string;
  name: string;
  category: Node['category'];
  origin: Node['origin'];
  effect: Node['effect'];
  inPorts: Record<string, string>;
  outPorts: Record<string, string>;
  settingNames: string[];
  portSummary: string;
  pick: LibraryPick;
  unavailableReason: string | null;
}

interface LibraryInput {
  nodes: Node[];
  /** The project's installed blocks: the contract does not say which blocks a step or a group can be made from. */
  blocks: ModuleBlock[];
  company: CompanyBlock[];
  actionsEnabled: boolean;
  logicEnabled: boolean;
  canInsertComposites: boolean;
}

const CATEGORIES: Node['category'][] = ['Start', 'AI', 'Apps', 'Data', 'Logic', 'Review', 'Delivery', 'Media'];

type PlainKind = 'agent' | 'approval' | 'wait' | 'action';

/** The contract's own names and categories, for when it could not be loaded. */
const STEP_FALLBACKS: Record<PlainKind, { name: string; category: Node['category'] }> = {
  agent: { name: 'Agent step', category: 'AI' },
  approval: { name: 'Approval', category: 'Review' },
  wait: { name: 'Wait', category: 'Review' },
  action: { name: 'Action', category: 'Apps' },
};

const DATA_TARGETS: DataTarget[] = ['transform', 'http_request'];
const LOGIC_TARGETS: DataTarget[] = ['condition'];

const TYPE_NAMES: Record<string, string> = {
  'aixle/string@1': 'text',
  'aixle/record@1': 'record',
  'aixle/file@1': 'file',
  'aixle/number@1': 'number',
  'aixle/integer@1': 'whole number',
  'aixle/boolean@1': 'yes/no value',
  'aixle/date@1': 'date',
  'aixle/datetime@1': 'date and time',
  'aixle/period@1': 'period',
};

const LIST = /^list<(.+)>$/;

export const typeName = (type: string): string => {
  const list = LIST.exec(type);
  if (list) return `list of ${typeName(list[1])}`;
  return TYPE_NAMES[type] ?? type;
};

const portSummary = (inPorts: Record<string, string>, outPorts: Record<string, string>) => {
  const side = (label: string, ports: Record<string, string>) => {
    const types = Object.values(ports).map(typeName);
    return types.length > 0 ? `${label}: ${types.join(', ')}` : null;
  };
  return [side('in', inPorts), side('out', outPorts)].filter(Boolean).join(' → ');
};

const settingNames = (settings: Record<string, unknown>) => {
  const properties = settings.properties;
  if (properties === null || typeof properties !== 'object' || Array.isArray(properties)) return [];
  return Object.keys(properties).sort();
};

const fromNode = (node: Node, pick: LibraryPick): LibraryEntry => ({
  id: node.id,
  name: node.name,
  category: node.category,
  origin: node.origin,
  effect: node.effect,
  inPorts: node.inPorts,
  outPorts: node.outPorts,
  settingNames: settingNames(node.settings),
  portSummary: portSummary(node.inPorts, node.outPorts),
  pick,
  unavailableReason: null,
});

const stepEntry = (kind: PlainKind, byId: Map<string, Node>): LibraryEntry => {
  const pick: LibraryPick = { kind: 'step', step: kind };
  const node = byId.get(`step:${kind}`);
  if (node) return fromNode(node, pick);
  return {
    id: `step:${kind}`,
    ...STEP_FALLBACKS[kind],
    origin: 'core',
    effect: null,
    inPorts: {},
    outPorts: {},
    settingNames: [],
    portSummary: '',
    pick,
    unavailableReason: null,
  };
};

const targetOf = (node: Node, targets: DataTarget[]): DataTarget | null => {
  const target = node.id.replace(/^action:/, '') as DataTarget;
  return node.id.startsWith('action:') && targets.includes(target) ? target : null;
};

const logicPick = (node: Node): LibraryPick | null => {
  if (node.id === 'step:run_workflow') return { kind: 'step', step: 'run_workflow' };
  if (node.id === 'step:for_each') return { kind: 'for_each' };
  const target = targetOf(node, LOGIC_TARGETS);
  return target ? { kind: 'data', target } : null;
};

const BLOCK = 'block:';

/** The pick for a contract node past the step kinds, or null when the palette would not show it. */
const contractPick = (node: Node, logicEnabled: boolean): LibraryPick | null => {
  if (node.category === 'Data') {
    const target = targetOf(node, DATA_TARGETS);
    return target ? { kind: 'data', target } : null;
  }
  if (node.category === 'Logic') return logicEnabled ? logicPick(node) : null;
  return node.id.startsWith(BLOCK) ? { kind: 'block', key: node.id.slice(BLOCK.length) } : null;
};

/** A block node as the palette lists it, or null when the palette hides it. Every built-in block is a composite. */
const blockEntry = (
  node: Node,
  key: string,
  blocks: Map<string, ModuleBlock>,
  canInsertComposites: boolean,
): LibraryEntry | null => {
  const entry = fromNode(node, { kind: 'block', key });
  if (node.origin === 'builtin') return canInsertComposites ? entry : null;
  const block = blocks.get(key);
  if (!block || !isListedBlock(block) || (isCompositeBlock(block) && !canInsertComposites)) return null;
  return block.available
    ? entry
    : { ...entry, unavailableReason: block.unavailableReason ?? 'This block is not available.' };
};

const companyCategory = (block: CompanyBlock): Node['category'] =>
  block.effect === 'send' || block.effect === 'irreversible' ? 'Delivery' : 'Apps';

const installEntry = (block: CompanyBlock): LibraryEntry => {
  const inPorts = block.ports.in ?? {};
  const outPorts = block.ports.out ?? {};
  return {
    id: `company:${block.package.ref}#${block.key}`,
    name: block.label,
    category: companyCategory(block),
    origin: 'company',
    effect: block.effect,
    inPorts,
    outPorts,
    settingNames: [],
    portSummary: portSummary(inPorts, outPorts),
    pick: { kind: 'install', entry: block },
    unavailableReason: block.available ? null : (block.unavailableReason ?? 'This block cannot be installed here.'),
  };
};

/** Every node the palette may offer, with the same gates the palette applies. */
export function libraryEntries({
  nodes,
  blocks,
  company,
  actionsEnabled,
  logicEnabled,
  canInsertComposites,
}: LibraryInput): LibraryEntry[] {
  const byId = new Map(nodes.map((node) => [node.id, node]));
  const kinds: PlainKind[] = actionsEnabled ? ['agent', 'approval', 'wait', 'action'] : ['agent', 'approval', 'wait'];
  const entries = kinds.map((kind) => stepEntry(kind, byId));
  if (!actionsEnabled) return entries;

  const byKey = new Map(blocks.map((block) => [block.key, block]));
  for (const node of nodes) {
    const pick = contractPick(node, logicEnabled);
    const entry =
      pick?.kind === 'block' ? blockEntry(node, pick.key, byKey, canInsertComposites) : pick && fromNode(node, pick);
    if (entry) entries.push(entry);
  }
  for (const block of company) {
    if (block.state !== 'available' || byId.has(`block:${block.key}`)) continue;
    if (block.executor === 'composite' && !canInsertComposites) continue;
    entries.push(installEntry(block));
  }
  return entries;
}

const fold = (text: string) =>
  text
    .normalize('NFD')
    .replace(/\p{Diacritic}/gu, '')
    .toLowerCase();

const inOrigin = (entry: LibraryEntry, origin: OriginFilter) => {
  if (origin === 'all') return true;
  if (origin === 'aixle') return entry.origin === 'core' || entry.origin === 'builtin';
  return entry.origin === origin;
};

const searchable = (entry: LibraryEntry) => [
  entry.name,
  entry.category,
  ...[...Object.values(entry.inPorts), ...Object.values(entry.outPorts)].map(typeName),
];

export function filterEntries(entries: LibraryEntry[], query: string, origin: OriginFilter): LibraryEntry[] {
  const wanted = fold(query.trim());
  return entries.filter(
    (entry) =>
      inOrigin(entry, origin) && (wanted === '' || searchable(entry).some((text) => fold(text).includes(wanted))),
  );
}

export function groupByCategory(entries: LibraryEntry[]): { category: Node['category']; entries: LibraryEntry[] }[] {
  return CATEGORIES.map((category) => ({
    category,
    entries: entries.filter((entry) => entry.category === category),
  })).filter((group) => group.entries.length > 0);
}

export function originsPresent(entries: LibraryEntry[]): OriginFilter[] {
  const origins: OriginFilter[] = ['project', 'company', 'aixle'];
  return ['all', ...origins.filter((origin) => entries.some((entry) => inOrigin(entry, origin)))];
}
