import type { ActionTarget } from '@/types/generated';

import { formatCostCents } from './formatUsage';

type Priced = Pick<ActionTarget, 'costCents' | 'unitCostCents' | 'quantityPath'>;

/** What a call to the target is estimated to cost, as the budget cap will count it; null when none is declared. */
export function estimateLabel(target: Priced): string | null {
  if (target.unitCostCents != null && target.quantityPath) {
    const unit = target.quantityPath.split('.').pop();
    return `${formatCostCents(target.unitCostCents)} × ${unit}`;
  }
  if (target.costCents) return `About ${formatCostCents(target.costCents)} per call`;
  return null;
}
