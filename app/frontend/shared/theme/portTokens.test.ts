import type { MantineTheme } from '@mantine/core';
import { describe, expect, it } from 'vitest';

import { cssVariablesResolver, mantineTheme } from './mantineTheme';

const FAMILIES = ['text', 'number', 'boolean', 'time', 'record', 'file', 'any'];
const resolved = cssVariablesResolver(mantineTheme as MantineTheme);
const SCHEMES = { light: resolved.light, dark: resolved.dark };

function relativeLuminance(hex: string): number {
  const channels = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
  const [r, g, b] = channels.map((c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

function contrastRatio(a: string, b: string): number {
  const [hi, lo] = [relativeLuminance(a), relativeLuminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

describe('port tokens', () => {
  it('defines every port token in light and dark', () => {
    for (const vars of Object.values(SCHEMES)) {
      for (const family of FAMILIES) {
        expect(vars[`--app-port-${family}`]).toMatch(/^#[0-9a-f]{6}$/i);
      }
    }
  });

  it('keeps every port token at 3:1 or more against the node background', () => {
    for (const [scheme, vars] of Object.entries(SCHEMES)) {
      for (const family of FAMILIES) {
        const ratio = contrastRatio(vars[`--app-port-${family}`], vars['--app-bg-paper']);
        expect(ratio, `${scheme} --app-port-${family}`).toBeGreaterThanOrEqual(3);
      }
    }
  });
});
