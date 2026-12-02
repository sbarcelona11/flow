import { formatCapCents } from './budgetCap';

export const FOR_EACH_DEFAULT_ITEMS = 25;

interface BodyEstimate {
  cents: number;
  /** The body also runs agent steps, which cannot be priced beforehand. */
  agents: boolean;
}

/**
 * What a For each is expected to cost, in words. `node` is the line on the node and in its settings ("× about $0.40
 * each"); `form` is the one in the form that starts the run. Informative only: the budget cap is what stops spending.
 */
export function forEachEstimateLine(maxItems: number, estimate: BodyEstimate, where: 'node' | 'form'): string {
  const upTo = `Up to ${maxItems} ${maxItems === 1 ? 'item' : 'items'}`;
  if (estimate.agents && estimate.cents === 0) return `${upTo}, agent steps not estimated`;
  const each = `about ${formatCapCents(estimate.cents)} each`;
  const line = where === 'node' ? `${upTo} × ${each}` : `${upTo}, ${each}`;
  return estimate.agents ? `${line}, agent steps not estimated` : line;
}
