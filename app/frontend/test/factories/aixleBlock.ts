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
  available: true,
  unavailableReason: null,
  ...overrides,
});
