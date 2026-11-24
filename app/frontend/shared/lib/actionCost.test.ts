import { describe, expect, it } from 'vitest';

import { estimateLabel, unitCostLine } from './actionCost';

describe('estimateLabel', () => {
  it('formats per call and per unit', () => {
    expect(estimateLabel({ costCents: 40, unitCostCents: null, quantityPath: null })).toBe('About $0.40 per call');
    expect(estimateLabel({ costCents: null, unitCostCents: 10, quantityPath: 'body.duration_seconds' })).toBe(
      '$0.10 × duration_seconds',
    );
  });

  it('prefers the per-unit cost when both are declared', () => {
    expect(estimateLabel({ costCents: 50, unitCostCents: 10, quantityPath: 'seconds' })).toBe('$0.10 × seconds');
  });

  it('says nothing when no cost is declared', () => {
    expect(estimateLabel({ costCents: null, unitCostCents: null, quantityPath: null })).toBeNull();
    expect(estimateLabel({ costCents: 0, unitCostCents: null, quantityPath: null })).toBeNull();
  });
});

describe('unitCostLine', () => {
  it('names the price and the argument that counts the units', () => {
    expect(unitCostLine({ unitCostCents: 10, quantityPath: 'body.duration_seconds' })).toBe(
      '$0.10 per body.duration_seconds (estimated before it is sent)',
    );
    expect(unitCostLine({ unitCostCents: null, quantityPath: null })).toBeNull();
  });
});
