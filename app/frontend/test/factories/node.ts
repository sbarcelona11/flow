import type { Node } from '@/types/generated';

export const buildNode = (overrides: Partial<Node> = {}): Node => ({
  id: 'step:agent',
  name: 'Agent step',
  category: 'AI',
  origin: 'core',
  inPorts: {},
  outPorts: {},
  settings: { type: 'object', additionalProperties: false, properties: {} },
  effect: null,
  connection: null,
  ...overrides,
});
