import type { AixleBlock } from '@/types/generated';

export const buildAixleBlock = (overrides: Partial<AixleBlock> = {}): AixleBlock => ({
  key: 'aixle/draft-with-agent@1',
  label: 'Draft with an agent',
  description: null,
  executor: 'composite',
  effect: null,
  version: 1,
  source: 'aixle',
  ports: { in: { brief: 'aixle/string@1' }, out: { draft: 'aixle/file@1' } },
  composite: {
    ports: {
      in: {
        brief: { type: 'aixle/string@1', description: null, targets: [], consumers: ['draft'], wholeArgument: false },
      },
      out: { draft: { type: 'aixle/file@1', step: 'draft', output: 'draft.md' } },
    },
    steps: [{ key: 'draft', name: 'Draft', kind: 'agent' }],
  },
  available: true,
  unavailableReason: null,
  ...overrides,
});
