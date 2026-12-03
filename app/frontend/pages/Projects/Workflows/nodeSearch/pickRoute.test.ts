import { describe, expect, it } from 'vitest';

import type { ModuleBlock } from '@/types/generated';
import { buildCompanyBlock } from 'test/factories/companyBlock';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildNode } from 'test/factories/node';

import { type LibraryEntry, libraryEntries } from './nodeLibrary';
import { blockRefusal, routePick } from './pickRoute';

const BLOCK_NODE = buildNode({ id: 'block:local/fetch@1', name: 'Fetch', category: 'Apps', origin: 'project' });
const BUILTIN_NODE = buildNode({ id: 'block:aixle/digest@1', name: 'Digest', category: 'AI', origin: 'builtin' });

const entries = (blocks: ModuleBlock[] = [buildBlock()]) =>
  libraryEntries({
    nodes: [
      buildNode({ id: 'action:transform', name: 'Transform data', category: 'Data' }),
      buildNode({ id: 'step:for_each', name: 'For each', category: 'Logic' }),
      BLOCK_NODE,
      BUILTIN_NODE,
    ],
    blocks,
    company: [buildCompanyBlock({ key: 'acme/lookup@1', label: 'Lookup' })],
    actionsEnabled: true,
    logicEnabled: true,
    canInsertComposites: true,
  });

const named = (name: string, list: LibraryEntry[] = entries()) => list.find((entry) => entry.name === name)!;

type Status = 'idle' | 'loading' | 'ready' | 'error';

const lookup = (blocks: ModuleBlock[], status: Status = 'ready', aixleStatus: Status = 'ready') => ({
  find: (key: string) => blocks.find((block) => block.key === key),
  status,
  aixleStatus,
});

describe('routePick', () => {
  it('drafts a step of the picked kind, at the position given', () => {
    const route = routePick(named('Agent step'), lookup([]));

    expect(route.route).toBe('draft');
    const step = route.route === 'draft' ? route.make([], { x: 10, y: 20 }) : null;
    expect(step).toMatchObject({ kind: 'agent', name: 'Session 1', canvasPosition: { x: 10, y: 20 } });
  });

  it('drafts a data step for a data node and a For each for the loop node', () => {
    const transform = routePick(named('Transform data'), lookup([]));
    const forEach = routePick(named('For each'), lookup([]));

    expect(transform.route === 'draft' && transform.make([], null)).toMatchObject({
      name: 'Transform data',
      kind: 'action',
      kindConfig: { target: 'transform', effect: 'read' },
    });
    expect(forEach.route === 'draft' && forEach.make([], null).kindConfig.forEach).toBeTruthy();
  });

  it('installs a company block the project does not have', () => {
    const route = routePick(named('Lookup'), lookup([]));

    expect(route).toMatchObject({ route: 'install', entry: { key: 'acme/lookup@1' } });
  });

  it('adds a known block, and refuses one that is not available', () => {
    const fetch = buildBlock();
    const off = buildBlock({ available: false, unavailableReason: 'Its connection is gone.' });

    expect(routePick(named('Fetch'), lookup([fetch]))).toEqual({ route: 'block', block: fetch });
    expect(routePick(named('Fetch'), lookup([off]))).toEqual({
      route: 'refused',
      message: 'Fetch was not added: Its connection is gone.',
    });
  });

  it('says why a block it does not know yet was not added', () => {
    expect(routePick(named('Fetch'), lookup([], 'loading'))).toEqual({
      route: 'refused',
      message: 'Fetch was not added: the block is still loading',
    });
    expect(routePick(named('Fetch'), lookup([], 'error'))).toEqual({
      route: 'refused',
      message: 'Fetch was not added: the blocks could not be loaded',
    });
    expect(routePick(named('Digest'), lookup([], 'ready', 'error'))).toEqual({
      route: 'refused',
      message: 'Digest was not added: the Aixle blocks could not be loaded',
    });
  });
});

describe('blockRefusal', () => {
  it('lets action and composite blocks through and refuses any other', () => {
    expect(blockRefusal(buildBlock())).toBeNull();
    expect(blockRefusal(buildCompositeBlock())).toBeNull();
    expect(blockRefusal(buildBlock({ label: 'Ask', executor: 'agent', target: null }))).toBe(
      'Ask was not added: it cannot be added to a workflow',
    );
    expect(blockRefusal(buildBlock({ label: 'Gone', available: false, unavailableReason: null }))).toBe(
      'Gone was not added: it is not available',
    );
  });
});
