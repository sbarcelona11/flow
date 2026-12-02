import { describe, expect, it } from 'vitest';

import { forEachEstimateLine } from './forEachEstimate';

describe('shared/lib/forEachEstimate', () => {
  it('shows the estimate line', () => {
    expect(forEachEstimateLine(25, { cents: 40, agents: false }, 'node')).toBe('Up to 25 items × about $0.40 each');
    expect(forEachEstimateLine(25, { cents: 40, agents: false }, 'form')).toBe('Up to 25 items, about $0.40 each');
    expect(forEachEstimateLine(10, { cents: 0, agents: false }, 'node')).toBe('Up to 10 items × about $0.00 each');
    expect(forEachEstimateLine(1, { cents: 0, agents: false }, 'form')).toBe('Up to 1 item, about $0.00 each');
  });

  it('says agent steps are not estimated', () => {
    expect(forEachEstimateLine(25, { cents: 0, agents: true }, 'node')).toBe(
      'Up to 25 items, agent steps not estimated',
    );
    expect(forEachEstimateLine(25, { cents: 40, agents: true }, 'node')).toBe(
      'Up to 25 items × about $0.40 each, agent steps not estimated',
    );
    expect(forEachEstimateLine(25, { cents: 40, agents: true }, 'form')).toBe(
      'Up to 25 items, about $0.40 each, agent steps not estimated',
    );
  });
});
