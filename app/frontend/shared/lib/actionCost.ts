import type { ActionTarget } from '@/types/generated';

import { formatCostCents } from './formatUsage';

/** The per-unit price of an operation, as the budget cap counts it; null when it has none. */
export function unitCostLine(operation: {
  unitCostCents?: number | null;
  quantityPath?: string | null;
}): string | null {
  if (operation.unitCostCents == null || !operation.quantityPath) return null;
  return `${formatCostCents(operation.unitCostCents)} per ${operation.quantityPath} (estimated before it is sent)`;
}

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
