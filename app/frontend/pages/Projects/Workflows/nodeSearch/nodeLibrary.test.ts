import { describe, expect, it } from 'vitest';

import type { Node } from '@/types/generated';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildNode } from 'test/factories/node';

import { filterEntries, groupByCategory, libraryEntries, originsPresent } from './nodeLibrary';

const contract: Node[] = [
  buildNode({ id: 'step:agent', name: 'Agent step', category: 'AI', outPorts: { output: 'aixle/file@1' } }),
  buildNode({ id: 'step:approval', name: 'Approval', category: 'Review' }),
  buildNode({ id: 'step:wait', name: 'Wait', category: 'Review' }),
  buildNode({ id: 'step:action', name: 'Action', category: 'Apps' }),
  buildNode({ id: 'step:run_workflow', name: 'Run a workflow', category: 'Logic' }),
  buildNode({ id: 'step:for_each', name: 'For each item', category: 'Logic' }),
  buildNode({ id: 'action:transform', name: 'Transform data', category: 'Data', effect: 'read' }),
  buildNode({ id: 'action:http_request', name: 'Read a URL', category: 'Data', effect: 'read' }),
  buildNode({ id: 'action:condition', name: 'Condition', category: 'Logic', effect: 'read' }),
  buildNode({ id: 'action:rest_operation', name: 'Call an API', category: 'Data', effect: 'read' }),
  buildNode({ id: 'action:switch', name: 'Switch', category: 'Logic', effect: 'read' }),
  buildNode({ id: 'block:acme/lookup@1', name: 'Lookup', category: 'Apps', origin: 'project', effect: 'read' }),
  buildNode({ id: 'block:aixle/summarize-text@1', name: 'Summarize text', category: 'AI', origin: 'builtin' }),
];

const notInstalled = buildCompanyBlock({ key: 'acme/notify@1', label: 'Notify', effect: 'send' });
const compositeNotInstalled = buildCompanyBlock({ key: 'acme/triage@1', label: 'Triage', executor: 'composite' });

const ids = (input: Partial<Parameters<typeof libraryEntries>[0]>) =>
  libraryEntries({
    nodes: contract,
    company: [notInstalled, compositeNotInstalled],
    actionsEnabled: true,
    logicEnabled: true,
    canInsertComposites: true,
    ...input,
  }).map((entry) => entry.id);

describe('libraryEntries', () => {
  it('offers only the three step kinds with actions off', () => {
    expect(ids({ actionsEnabled: false })).toEqual(['step:agent', 'step:approval', 'step:wait']);
    expect(ids({ actionsEnabled: false, logicEnabled: true })).toEqual(['step:agent', 'step:approval', 'step:wait']);
  });

  it('offers exactly the palette set with actions on and logic off', () => {
    expect(ids({ logicEnabled: false })).toEqual([
      'step:agent',
      'step:approval',
      'step:wait',
      'step:action',
      'action:transform',
      'action:http_request',
      'block:acme/lookup@1',
      'block:aixle/summarize-text@1',
      'company:acme/notify@1',
      'company:acme/triage@1',
    ]);
  });

  it('adds the logic nodes the palette shows when logic is on', () => {
    expect(ids({})).toEqual([
      'step:agent',
      'step:approval',
      'step:wait',
      'step:action',
      'step:run_workflow',
      'step:for_each',
      'action:transform',
      'action:http_request',
      'action:condition',
      'block:acme/lookup@1',
      'block:aixle/summarize-text@1',
      'company:acme/notify@1',
      'company:acme/triage@1',
    ]);
  });

  it('leaves composite blocks out where they cannot be inserted', () => {
    expect(ids({ canInsertComposites: false })).toEqual([
      'step:agent',
      'step:approval',
      'step:wait',
      'step:action',
      'step:run_workflow',
      'step:for_each',
      'action:transform',
      'action:http_request',
      'action:condition',
      'block:acme/lookup@1',
      'company:acme/notify@1',
    ]);
  });

  it('maps each entry onto the insertion it stands for', () => {
    const picks = Object.fromEntries(
      libraryEntries({
        nodes: contract,
        company: [notInstalled],
        actionsEnabled: true,
        logicEnabled: true,
        canInsertComposites: true,
      }).map((entry) => [entry.id, entry.pick]),
    );
    expect(picks).toEqual({
      'step:agent': { kind: 'step', step: 'agent' },
      'step:approval': { kind: 'step', step: 'approval' },
      'step:wait': { kind: 'step', step: 'wait' },
      'step:action': { kind: 'step', step: 'action' },
      'step:run_workflow': { kind: 'step', step: 'run_workflow' },
      'step:for_each': { kind: 'for_each' },
      'action:transform': { kind: 'data', target: 'transform' },
      'action:http_request': { kind: 'data', target: 'http_request' },
      'action:condition': { kind: 'data', target: 'condition' },
      'block:acme/lookup@1': { kind: 'block', key: 'acme/lookup@1' },
      'block:aixle/summarize-text@1': { kind: 'block', key: 'aixle/summarize-text@1' },
      'company:acme/notify@1': { kind: 'install', entry: notInstalled },
    });
  });

  it('lists the four step kinds when the contract is empty', () => {
    const entries = libraryEntries({
      nodes: [],
      company: [],
      actionsEnabled: true,
      logicEnabled: true,
      canInsertComposites: true,
    });
    expect(entries.map(({ id, name, category, origin, pick }) => ({ id, name, category, origin, pick }))).toEqual([
      { id: 'step:agent', name: 'Session', category: 'AI', origin: 'core', pick: { kind: 'step', step: 'agent' } },
      {
        id: 'step:approval',
        name: 'Approval',
        category: 'Review',
        origin: 'core',
        pick: { kind: 'step', step: 'approval' },
      },
      { id: 'step:wait', name: 'Wait', category: 'Review', origin: 'core', pick: { kind: 'step', step: 'wait' } },
      { id: 'step:action', name: 'Action', category: 'Apps', origin: 'core', pick: { kind: 'step', step: 'action' } },
    ]);
  });

  it('does not list an installed company block twice', () => {
    const installedNode = buildNode({ id: 'block:acme/crm@2', name: 'CRM', category: 'Apps', origin: 'company' });
    const entries = libraryEntries({
      nodes: [installedNode],
      company: [
        buildCompanyBlock({ key: 'acme/crm@2', label: 'CRM', state: 'installed' }),
        buildCompanyBlock({ key: 'acme/old@1', label: 'Old', state: 'update_available' }),
        buildCompanyBlock({ key: 'acme/gone@1', label: 'Gone', state: 'revoked' }),
        buildCompanyBlock({ key: 'acme/crm@2', label: 'CRM', state: 'available' }),
      ],
      actionsEnabled: true,
      logicEnabled: false,
      canInsertComposites: true,
    });
    expect(entries.filter((entry) => entry.name === 'CRM')).toEqual([
      expect.objectContaining({
        id: 'block:acme/crm@2',
        origin: 'company',
        pick: { kind: 'block', key: 'acme/crm@2' },
      }),
    ]);
    expect(entries.filter((entry) => entry.pick.kind === 'install')).toEqual([]);
  });

  it('carries the reason a company block cannot be installed', () => {
    const blocked = buildCompanyBlock({ available: false, unavailableReason: 'Needs a Slack connector.' });
    const [entry] = libraryEntries({
      nodes: [],
      company: [blocked, notInstalled],
      actionsEnabled: true,
      logicEnabled: false,
      canInsertComposites: true,
    }).filter((each) => each.origin === 'company');
    expect(entry).toMatchObject({
      id: 'company:acme/lookup@1',
      name: 'Lookup',
      category: 'Apps',
      origin: 'company',
      effect: 'read',
      outPorts: { items: 'aixle/string@1' },
      unavailableReason: 'Needs a Slack connector.',
    });
    expect(
      libraryEntries({
        nodes: [],
        company: [notInstalled],
        actionsEnabled: true,
        logicEnabled: false,
        canInsertComposites: true,
      }).find((each) => each.origin === 'company'),
    ).toMatchObject({ category: 'Delivery', unavailableReason: null });
  });

  it('summarises ports with short type names', () => {
    const [entry] = libraryEntries({
      nodes: [
        buildNode({
          id: 'block:acme/report@1',
          name: 'Report',
          origin: 'project',
          inPorts: { body: 'aixle/string@1', row: 'aixle/record@1', rows: 'list<aixle/record@1>' },
          outPorts: { report: 'aixle/file@1', odd: 'acme/thing@3' },
          settings: { type: 'object', properties: { zeta: {}, alpha: {} } },
        }),
      ],
      company: [],
      actionsEnabled: true,
      logicEnabled: false,
      canInsertComposites: true,
    }).filter((each) => each.origin === 'project');
    expect(entry.portSummary).toBe('in: text, record, list of record → out: file, acme/thing@3');
    expect(entry.settingNames).toEqual(['alpha', 'zeta']);
    expect(entry.inPorts).toEqual({ body: 'aixle/string@1', row: 'aixle/record@1', rows: 'list<aixle/record@1>' });
  });

  it('gives an empty summary to a node without ports and a one-sided one otherwise', () => {
    const entries = libraryEntries({
      nodes: contract,
      company: [],
      actionsEnabled: true,
      logicEnabled: false,
      canInsertComposites: true,
    });
    expect(entries.find((entry) => entry.id === 'step:wait')?.portSummary).toBe('');
    expect(entries.find((entry) => entry.id === 'step:agent')?.portSummary).toBe('out: file');
  });
});

describe('filterEntries', () => {
  const entries = libraryEntries({
    nodes: [
      ...contract,
      buildNode({ id: 'block:acme/resume@1', name: 'Résumé parser', category: 'Apps', origin: 'project' }),
      buildNode({
        id: 'block:acme/crm@2',
        name: 'CRM',
        category: 'Apps',
        origin: 'company',
        inPorts: { note: 'aixle/string@1' },
      }),
    ],
    company: [notInstalled],
    actionsEnabled: true,
    logicEnabled: true,
    canInsertComposites: true,
  });
  const found = (query: string, origin: Parameters<typeof filterEntries>[2] = 'all') =>
    filterEntries(entries, query, origin).map((entry) => entry.id);

  it('returns every entry for an empty query', () => {
    expect(found('')).toEqual(entries.map((entry) => entry.id));
    expect(found('   ')).toEqual(entries.map((entry) => entry.id));
  });

  it('matches name, category and port summary regardless of case and accents', () => {
    expect(found('RESUME')).toEqual(['block:acme/resume@1']);
    expect(found('résumé')).toEqual(['block:acme/resume@1']);
    expect(found('read a')).toEqual(['action:http_request']);
    expect(found('review')).toEqual(['step:approval', 'step:wait']);
    expect(found('in: text')).toEqual(['block:acme/crm@2']);
  });

  it('narrows by origin, with Aixle keeping core and built-in nodes', () => {
    expect(found('', 'company')).toEqual(['block:acme/crm@2', 'company:acme/notify@1']);
    expect(found('', 'project')).toEqual(['block:acme/lookup@1', 'block:acme/resume@1']);
    expect(found('', 'aixle')).toEqual([
      'step:agent',
      'step:approval',
      'step:wait',
      'step:action',
      'step:run_workflow',
      'step:for_each',
      'action:transform',
      'action:http_request',
      'action:condition',
      'block:aixle/summarize-text@1',
    ]);
    expect(found('notify', 'project')).toEqual([]);
  });
});

describe('groupByCategory', () => {
  it('groups in the contract category order and leaves empty categories out', () => {
    const entries = libraryEntries({
      nodes: [
        buildNode({ id: 'step:wait', name: 'Wait', category: 'Review' }),
        buildNode({ id: 'block:acme/post@1', name: 'Post', category: 'Delivery', origin: 'project' }),
        buildNode({ id: 'step:agent', name: 'Agent step', category: 'AI' }),
        buildNode({ id: 'block:acme/image@1', name: 'Image', category: 'Media', origin: 'project' }),
        buildNode({ id: 'action:transform', name: 'Transform data', category: 'Data' }),
      ],
      company: [],
      actionsEnabled: true,
      logicEnabled: false,
      canInsertComposites: true,
    });
    expect(
      groupByCategory(entries).map(({ category, entries: inside }) => [category, inside.map((e) => e.id)]),
    ).toEqual([
      ['AI', ['step:agent']],
      ['Apps', ['step:action']],
      ['Data', ['action:transform']],
      ['Review', ['step:approval', 'step:wait']],
      ['Delivery', ['block:acme/post@1']],
      ['Media', ['block:acme/image@1']],
    ]);
  });
});

describe('originsPresent', () => {
  const input = { actionsEnabled: true, logicEnabled: false, canInsertComposites: true };

  it('offers Company only when some entry comes from the company', () => {
    expect(originsPresent(libraryEntries({ ...input, nodes: contract, company: [] }))).toEqual([
      'all',
      'project',
      'aixle',
    ]);
    expect(originsPresent(libraryEntries({ ...input, nodes: contract, company: [notInstalled] }))).toEqual([
      'all',
      'project',
      'company',
      'aixle',
    ]);
  });
});
