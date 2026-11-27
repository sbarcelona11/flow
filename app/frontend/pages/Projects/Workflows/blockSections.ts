import type { AixleBlock, CompanyBlock, ModuleBlock } from '@/types/generated';

import { isActionBlock, isCompositeBlock } from './useBlocks';

export interface LibrarySections {
  project: ModuleBlock[];
  company: CompanyBlock[];
  aixle: AixleBlock[];
}

interface Searchable {
  label: string;
  description: string | null;
}

const matcher = (query: string) => {
  const needle = query.trim().toLowerCase();
  return (block: Searchable) => `${block.label} ${block.description ?? ''}`.toLowerCase().includes(needle);
};

/** What each tab lists. An unusable project block stays so its reason can be shown. */
export function librarySections(
  blocks: ModuleBlock[],
  company: CompanyBlock[],
  aixle: AixleBlock[],
  query: string,
): LibrarySections {
  const matches = matcher(query);
  return {
    project: blocks
      .filter(
        (block) => block.source === 'project' && (isActionBlock(block) || isCompositeBlock(block) || !block.available),
      )
      .filter(matches),
    company: company.filter(matches),
    aixle: aixle.filter(matches),
  };
}

/** An Aixle block in the shape the composite insertion takes; the server expands it from its `aixle/` ref. */
export const aixleAsBlock = (block: AixleBlock): ModuleBlock => ({
  key: block.key,
  label: block.label,
  executor: 'composite',
  config: {},
  status: 'valid',
  reason: null,
  unresolved: false,
  effect: null,
  origin: 'builtin',
  reviewState: null,
  source: 'project',
  version: block.version,
  fromPackage: null,
  available: block.available,
  unavailableReason: block.unavailableReason,
  description: block.description,
  ports: block.ports,
  composite: {
    ports: {
      in: Object.fromEntries(
        Object.entries(block.ports.in ?? {}).map(([name, type]) => [name, { type, description: null, targets: [] }]),
      ),
      out: Object.fromEntries(
        Object.entries(block.ports.out ?? {}).map(([name, type]) => [name, { type, step: '', output: '' }]),
      ),
    },
    steps: [],
  },
  target: null,
});

/** The blocks a group or step can be looked up in: the project's and the loaded Aixle ones. */
export const withAixle = (blocks: ModuleBlock[], aixle: AixleBlock[]): ModuleBlock[] =>
  aixle.length === 0 ? blocks : [...blocks, ...aixle.map(aixleAsBlock)];
