import { afterEach, describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { buildStep } from 'test/factories/step';

import { inlineSettingsFor, literalValue, literalWidgetFor } from './inlineSettings';

const step = (kind: Step['kind'], kindConfig: Step['kindConfig'] = {}) => buildStep({ kind, kindConfig });

describe('inlineSettingsFor', () => {
  it('offers no inline settings for an agent step', () => {
    expect(inlineSettingsFor(step('agent'))).toEqual({ settings: [], extras: {} });
  });

  it('offers the wait setting on a wait step', () => {
    expect(inlineSettingsFor(step('wait', { delaySeconds: 3600 }))).toEqual({ settings: ['wait'], extras: {} });
  });

  it('offers the approval timeout and a reviewers summary on an approval step', () => {
    const approval = step('approval', {
      reviewers: [
        { type: 'user', id: 1 },
        { type: 'team', id: 2 },
      ],
    });
    expect(inlineSettingsFor(approval)).toEqual({
      settings: ['approvalTimeout'],
      extras: { reviewersSummary: 'Reviewers: 2' },
    });
    expect(inlineSettingsFor(step('approval')).extras.reviewersSummary).toBe('No reviewers');
  });

  it('offers the output format and the first expression line on a transform', () => {
    const transform = step('action', { target: 'transform', expression: '\n  rows[0]  \nrows[1]' });
    expect(inlineSettingsFor(transform)).toEqual({
      settings: ['transformFormat'],
      extras: { expressionLine: 'rows[0]' },
    });
    expect(inlineSettingsFor(step('action', { target: 'transform' })).extras.expressionLine).toBe('No expression yet');
  });

  it('offers the timeout on an HTTP request', () => {
    expect(inlineSettingsFor(step('action', { target: 'http_request' }))).toEqual({
      settings: ['httpTimeout'],
      extras: {},
    });
  });

  it('offers nothing on a plain action, a condition, a block, a workflow call or a For each', () => {
    const none = [
      step('action', { target: 'mcp_tool' }),
      step('action', { target: 'condition', expression: 'ok' }),
      step('action', { target: 'transform', block: 'acme/reshape@1', expression: 'a' }),
      step('run_workflow', { workflowId: 3 }),
      step('run_workflow', { workflowId: 3, forEach: { items: { context: 'rows' } } }),
    ];
    for (const s of none) expect(inlineSettingsFor(s)).toEqual({ settings: [], extras: {} });
  });
});

describe('literalWidgetFor', () => {
  it('picks the widget of the port type', () => {
    expect(literalWidgetFor('aixle/string@1')).toBe('text');
    expect(literalWidgetFor('aixle/number@1')).toBe('number');
    expect(literalWidgetFor('aixle/integer@1')).toBe('integer');
    expect(literalWidgetFor('aixle/boolean@1')).toBe('switch');
    expect(literalWidgetFor('aixle/date@1')).toBe('date');
    expect(literalWidgetFor('aixle/datetime@1')).toBe('datetime');
  });

  it('gives a period text', () => {
    expect(literalWidgetFor('aixle/period@1')).toBe('text');
  });

  it('gives no widget for a record, a file, an untyped port or a list', () => {
    expect(literalWidgetFor('aixle/record@1')).toBeNull();
    expect(literalWidgetFor('aixle/file@1')).toBeNull();
    expect(literalWidgetFor(null)).toBeNull();
    expect(literalWidgetFor('list<aixle/string@1>')).toBeNull();
    expect(literalWidgetFor('list<aixle/number@1>')).toBeNull();
  });
});

describe('literalValue', () => {
  afterEach(() => vi.unstubAllEnvs());

  it('stores text trimmed', () => {
    expect(literalValue('text', '  Acme  ')).toBe('Acme');
  });

  it('stores a number port literal as a number', () => {
    expect(literalValue('number', 12.5)).toBe(12.5);
    expect(literalValue('number', '3.25')).toBe(3.25);
  });

  it('rounds an integer', () => {
    expect(literalValue('integer', 2.6)).toBe(3);
    expect(literalValue('integer', '4')).toBe(4);
  });

  it('refuses text that would read as a binding', () => {
    expect(literalValue('text', '{{output:new-1:rows.json}}')).toBeUndefined();
    expect(literalValue('text', 'Total: {{output:12:sum.json}}')).toBeUndefined();
    expect(literalValue('text', 'Literal {{output: not a token')).toBe('Literal {{output: not a token');
  });

  it('stores a switch as a boolean and never removes it', () => {
    expect(literalValue('switch', true)).toBe(true);
    expect(literalValue('switch', false)).toBe(false);
    expect(literalValue('switch', null)).toBe(false);
  });

  it('stores a date as YYYY-MM-DD', () => {
    vi.stubEnv('TZ', 'America/New_York');
    expect(literalValue('date', '2026-12-04')).toBe('2026-12-04');
    expect(literalValue('date', new Date(2026, 11, 4, 23, 30))).toBe('2026-12-04');
  });

  it('stores a date and time with the browser offset', () => {
    vi.stubEnv('TZ', 'America/New_York');
    expect(literalValue('datetime', '2026-07-01 09:00:00')).toBe('2026-07-01T09:00:00-04:00');
    expect(literalValue('datetime', new Date(2026, 0, 1, 9, 30))).toBe('2026-01-01T09:30:00-05:00');
  });

  it('removes the literal when the field is cleared', () => {
    expect(literalValue('text', '   ')).toBeUndefined();
    expect(literalValue('number', null)).toBeUndefined();
    expect(literalValue('number', '')).toBeUndefined();
    expect(literalValue('integer', null)).toBeUndefined();
    expect(literalValue('date', null)).toBeUndefined();
    expect(literalValue('date', '')).toBeUndefined();
    expect(literalValue('datetime', null)).toBeUndefined();
  });
});
