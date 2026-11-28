import { afterEach, describe, expect, it, vi } from 'vitest';

import {
  fieldErrors,
  initialValues,
  invalidNumbers,
  payloadValues,
  type RunInput,
  withBrowserOffset,
} from './runInputs';

const input = (name: string, label: string, type: RunInput['type'] = 'aixle/string@1'): RunInput => ({
  name,
  label,
  type,
  required: false,
});

describe('fieldErrors', () => {
  it('matches a message to the input whose label it starts with', () => {
    const result = fieldErrors([input('a', 'Region'), input('b', 'Since')], ['Since: is required']);
    expect(result.byName).toEqual({ b: 'is required' });
    expect(result.rest).toEqual([]);
  });

  it('picks the longest label when one label starts with another', () => {
    const result = fieldErrors([input('a', 'A'), input('b', 'A: b')], ['A: b: is required', 'A: is required']);
    expect(result.byName).toEqual({ a: 'is required', b: 'is required' });
  });

  it('does not guess between inputs that share a label', () => {
    const result = fieldErrors([input('a', 'Date'), input('b', 'Date')], ['Date: is required']);
    expect(result.byName).toEqual({});
    expect(result.rest).toEqual(['Date: is required']);
  });

  it('keeps messages that belong to no input', () => {
    const result = fieldErrors(
      [input('a', 'Region')],
      ['zzz: is not an input of this workflow', 'and 3 more are not inputs of this workflow'],
    );
    expect(result.rest).toEqual([
      'zzz: is not an input of this workflow',
      'and 3 more are not inputs of this workflow',
    ]);
  });
});

describe('numbers while typing', () => {
  const n = input('n', 'Count', 'aixle/number@1');

  it('sends a typed decimal as a number', () => {
    expect(payloadValues([n], { n: '1.5' })).toEqual({ n: 1.5 });
    expect(payloadValues([n], { n: '1.' })).toEqual({ n: 1 });
  });

  it('never sends NaN: a lone minus is a blank that is flagged as invalid', () => {
    expect(payloadValues([n], { n: '-' })).toEqual({});
    expect(invalidNumbers([n], { n: '-' })).toEqual(['Count']);
    expect(invalidNumbers([n], { n: '1.' })).toEqual([]);
  });
});

describe('date and time', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it('carries the offset in force at that moment, daylight saving included', () => {
    vi.stubEnv('TZ', 'America/New_York');
    expect(withBrowserOffset('2026-07-01T09:00')).toBe('2026-07-01T09:00:00-04:00');
    expect(withBrowserOffset('2026-01-01T09:00')).toBe('2026-01-01T09:00:00-05:00');
  });

  it('keeps the seconds of a stored default', () => {
    vi.stubEnv('TZ', 'UTC');
    const values = initialValues([{ ...input('t', 'At', 'aixle/datetime@1'), default: '2026-11-01T09:00:30+00:00' }]);
    expect(values.t).toBe('2026-11-01T09:00:30');
  });
});
