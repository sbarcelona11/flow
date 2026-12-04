import { describe, expect, it } from 'vitest';

import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';

import type { PortPair, Verdict } from '../canvas/usePortCheck';

import type { LibraryEntry } from './nodeLibrary';
import { candidatePairs, type TypedOrigin, typedOffers } from './typedSearch';

const TEXT = 'aixle/string@1';
const RECORD = 'aixle/record@1';
const FILE = 'aixle/file@1';

const entry = (overrides: Partial<LibraryEntry> & Pick<LibraryEntry, 'id' | 'pick'>): LibraryEntry => ({
  name: overrides.id,
  category: 'Apps',
  origin: 'project',
  effect: null,
  inPorts: {},
  outPorts: {},
  settingNames: [],
  portSummary: '',
  unavailableReason: null,
  ...overrides,
});

const blockEntry = (key: string, overrides: Partial<LibraryEntry> = {}) =>
  entry({ id: `block:${key}`, pick: { kind: 'block', key }, ...overrides });

const fromOut: TypedOrigin = {
  nodeId: '7',
  handleId: 'out:report',
  side: 'out',
  type: TEXT,
  file: 'report.json',
  fromStart: false,
};

const fromIn: TypedOrigin = { nodeId: '8', handleId: 'in:body', side: 'in', type: TEXT, fromStart: false };

const fromStart: TypedOrigin = {
  nodeId: 'start',
  handleId: 'out:ctx:topic',
  side: 'out',
  type: TEXT,
  fromStart: true,
};

const lookup = buildBlock({ key: 'acme/lookup@1', ports: { in: { query: TEXT, filter: RECORD }, out: {} } });
const lookupEntry = blockEntry('acme/lookup@1', { inPorts: { query: TEXT, filter: RECORD } });
const flow = buildCompositeBlock(
  { key: 'acme/flow@1' },
  {
    ports: {
      in: { invoice: { type: 'string', description: null, targets: [], consumers: [], wholeArgument: true } },
      out: { sent: { type: 'string', step: 'send_invoice', output: 'sent.md' } },
    },
  },
);
const flowEntry = blockEntry('acme/flow@1', { inPorts: { invoice: 'string' }, outPorts: { sent: 'string' } });

const ok = (note: string | null = null): Verdict => ({ ok: true, reason: null, note });
const refused: Verdict = { ok: false, reason: 'does not fit', note: null };

describe('candidatePairs', () => {
  it('pairs an out port with every in port of each block entry', () => {
    const company = buildCompanyBlock({ key: 'acme/notify@1', ports: { in: { to: TEXT }, out: {} } });
    const install = entry({
      id: 'company:acme/crm@1#acme/notify@1',
      origin: 'company',
      inPorts: { to: TEXT },
      pick: { kind: 'install', entry: company },
    });

    expect(candidatePairs([lookupEntry, install], fromOut, [lookup])).toEqual([
      { entryId: lookupEntry.id, port: 'query', type: TEXT, pair: { from: TEXT, to: TEXT, file: 'report.json' } },
      { entryId: lookupEntry.id, port: 'filter', type: RECORD, pair: { from: TEXT, to: RECORD, file: 'report.json' } },
      { entryId: install.id, port: 'to', type: TEXT, pair: { from: TEXT, to: TEXT, file: 'report.json' } },
    ]);
  });

  it('offers only composite blocks from a Start output', () => {
    const builtin = blockEntry('aixle/summarize-text@1', { origin: 'builtin', inPorts: { text: TEXT } });
    const compositeInstall = entry({
      id: 'company:acme/crm@1#acme/triage@1',
      origin: 'company',
      inPorts: { ticket: TEXT },
      pick: { kind: 'install', entry: buildCompanyBlock({ key: 'acme/triage@1', executor: 'composite' }) },
    });
    const plainInstall = entry({
      id: 'company:acme/crm@1#acme/notify@1',
      origin: 'company',
      inPorts: { to: TEXT },
      pick: { kind: 'install', entry: buildCompanyBlock({ key: 'acme/notify@1' }) },
    });
    const entries = [lookupEntry, flowEntry, builtin, compositeInstall, plainInstall];

    expect(candidatePairs(entries, fromStart, [lookup, flow]).map((fit) => fit.entryId)).toEqual([
      flowEntry.id,
      builtin.id,
      compositeInstall.id,
    ]);
  });

  it('leaves out wrapper blocks when dragging from an out port', () => {
    const wrapper = buildBlock({
      key: 'acme/wrap@1',
      target: { ...(lookup.target as NonNullable<typeof lookup.target>), type: 'wrapper' },
    });
    const wrapperEntry = blockEntry('acme/wrap@1', { inPorts: { input: TEXT }, outPorts: { output: TEXT } });

    expect(candidatePairs([wrapperEntry, lookupEntry], fromOut, [wrapper, lookup]).map((fit) => fit.entryId)).toEqual([
      lookupEntry.id,
      lookupEntry.id,
    ]);
    expect(candidatePairs([wrapperEntry], fromIn, [wrapper]).map((fit) => fit.port)).toEqual(['output']);
  });

  it('reads a candidate out port as the file the block saves it as', () => {
    const fetcher = buildBlock({
      key: 'acme/fetch@1',
      outputFile: 'page.html',
      ports: { in: {}, out: { page: FILE, meta: RECORD } },
    });
    const fetchEntry = blockEntry('acme/fetch@1', { outPorts: { page: FILE, meta: RECORD } });
    const unknown = blockEntry('acme/gone@1', { outPorts: { result: TEXT } });

    expect(candidatePairs([fetchEntry, flowEntry, unknown], fromIn, [fetcher, flow])).toEqual([
      { entryId: fetchEntry.id, port: 'page', type: FILE, pair: { from: FILE, to: TEXT, file: 'page.html' } },
      { entryId: fetchEntry.id, port: 'meta', type: RECORD, pair: { from: RECORD, to: TEXT, file: 'meta.json' } },
      { entryId: flowEntry.id, port: 'sent', type: 'string', pair: { from: 'string', to: TEXT, file: 'sent.md' } },
      { entryId: unknown.id, port: 'result', type: TEXT, pair: { from: TEXT, to: TEXT } },
    ]);
  });

  it('marks a whole-argument group input as JSON argument', () => {
    const intoGroup: TypedOrigin = { ...fromIn, nodeId: 'group:abc', handleId: 'in:invoice', wholeArgument: true };

    expect(candidatePairs([flowEntry], fromOut, [flow]).map((fit) => fit.pair)).toEqual([
      { from: TEXT, to: 'string', file: 'report.json', jsonArgument: true },
    ]);
    expect(candidatePairs([lookupEntry], fromOut, [lookup]).every((fit) => !('jsonArgument' in fit.pair))).toBe(true);
    expect(candidatePairs([flowEntry], intoGroup, [flow]).map((fit) => fit.pair)).toEqual([
      { from: 'string', to: TEXT, file: 'sent.md', jsonArgument: true },
    ]);
    expect(candidatePairs([flowEntry], fromIn, [flow]).map((fit) => fit.pair)).toEqual([
      { from: 'string', to: TEXT, file: 'sent.md' },
    ]);
  });

  it('ignores step kinds, data and logic entries', () => {
    const others = [
      entry({
        id: 'step:agent',
        inPorts: { prompt: TEXT },
        outPorts: { output: FILE },
        pick: { kind: 'step', step: 'agent' },
      }),
      entry({
        id: 'action:transform',
        inPorts: { input: TEXT },
        outPorts: { output: TEXT },
        pick: { kind: 'data', target: 'transform' },
      }),
      entry({ id: 'step:for_each', inPorts: { items: TEXT }, outPorts: { item: TEXT }, pick: { kind: 'for_each' } }),
    ];

    expect(candidatePairs(others, fromOut, [])).toEqual([]);
    expect(candidatePairs(others, fromIn, [])).toEqual([]);
  });
});

describe('typedOffers', () => {
  const fetcher = blockEntry('acme/fetch@1', { inPorts: { url: TEXT, headers: RECORD } });
  const entries = [lookupEntry, fetcher];
  const fits = candidatePairs([fetcher, lookupEntry], fromOut, [lookup]);
  const answers = (table: Record<string, Verdict>) => (pair: PortPair) => table[pair.to as string];

  it('drops fits the server refused and keeps its note', () => {
    const verdict = answers({ [TEXT]: ok('read as text'), [RECORD]: refused });

    expect(typedOffers(fits, entries, verdict, false)).toEqual([
      { entry: lookupEntry, port: 'query', type: TEXT, note: 'read as text', checked: true },
      { entry: fetcher, port: 'url', type: TEXT, note: 'read as text', checked: true },
    ]);
  });

  it('keeps unchecked fits only when the check failed', () => {
    const verdict = answers({ [RECORD]: ok() });

    expect(typedOffers(fits, entries, verdict, false)).toEqual([
      { entry: lookupEntry, port: 'filter', type: RECORD, note: null, checked: true },
      { entry: fetcher, port: 'headers', type: RECORD, note: null, checked: true },
    ]);
    expect(typedOffers(fits, entries, verdict, true)).toEqual([
      { entry: lookupEntry, port: 'query', type: TEXT, note: null, checked: false },
      { entry: lookupEntry, port: 'filter', type: RECORD, note: null, checked: true },
      { entry: fetcher, port: 'url', type: TEXT, note: null, checked: false },
      { entry: fetcher, port: 'headers', type: RECORD, note: null, checked: true },
    ]);
  });
});
