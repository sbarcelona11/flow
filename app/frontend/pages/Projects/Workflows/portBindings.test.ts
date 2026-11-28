import { describe, expect, it } from 'vitest';

import type { Step } from '@/types/generated';
import { buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';

import { bindingsOf, isLegacyInstance, producerHandle } from './portBindings';

const INSTANCE = '11111111-1111-4111-8111-111111111111';
const member = (id: number, node: string, patch: Partial<Step> = {}) =>
  buildStep({ id, position: id, composite: { ref: 'local/invoice-flow@1', instance: INSTANCE, node }, ...patch });

describe('portBindings', () => {
  it('calls an instance legacy only when it is a block whose every step stores no bindings', () => {
    const stored = { invoice: { literal: 'x' } };

    expect(isLegacyInstance([member(2, 'a'), member(3, 'b')])).toBe(true);
    expect(isLegacyInstance([member(2, 'a', { portBindings: stored })])).toBe(false);
    expect(isLegacyInstance([buildStep({ id: 9 })])).toBe(false);
    expect(isLegacyInstance([])).toBe(false);
  });

  it('treats a step without the field like one with null, in both helpers', () => {
    const draft = member(2, 'a', { portBindings: undefined });

    expect(isLegacyInstance([draft])).toBe(true);
    expect(bindingsOf([draft])).toBeNull();
  });

  it('reads the map the instance stores, or null for a legacy one', () => {
    const stored = { invoice: { literal: 'x' } };

    expect(bindingsOf([member(2, 'a', { portBindings: stored }), member(3, 'b', { portBindings: stored })])).toEqual(
      stored,
    );
    expect(bindingsOf([member(2, 'a')])).toBeNull();
  });

  describe('producerHandle', () => {
    const flow = buildCompositeBlock();
    const fetchBlock = {
      ...buildCompositeBlock({ key: 'fetch', executor: 'action', ports: { in: {}, out: { rows: 'list<row>' } } }),
      composite: null,
    };
    const action = buildStep({
      id: 1,
      kind: 'action',
      kindConfig: { target: 'mcp_tool', block: 'fetch', arguments: {}, effect: 'read' },
    });
    const agent = buildStep({ id: 5 });
    const steps = [action, agent, member(2, 'summarise'), member(3, 'send_invoice')];
    const blocks = [fetchBlock, flow];

    it('names the group and out port of a collapsed producer instance', () => {
      expect(producerHandle(steps, blocks, new Set(), { step: 3, file: 'sent.json' })).toEqual({
        node: `group:${INSTANCE}`,
        handle: 'out:sent',
      });
    });

    it('names the step itself for a producer inside an expanded instance', () => {
      expect(producerHandle(steps, blocks, new Set([INSTANCE]), { step: 3, file: 'sent.json' })).toEqual({
        node: '3',
        handle: 'out',
      });
    });

    it('names the out port of an action block step, and the plain out of an agent', () => {
      expect(producerHandle(steps, blocks, new Set(), { step: 1, file: 'rows.json' })).toEqual({
        node: '1',
        handle: 'out:rows',
      });
      expect(producerHandle(steps, blocks, new Set(), { step: 5, file: 'plan.md' })).toEqual({
        node: '5',
        handle: 'out',
      });
    });

    it('finds a step still to be saved by its draft key and none for a missing step', () => {
      const draft = buildStep({ id: -2 });

      expect(producerHandle([draft], blocks, new Set(), { step: 'new-2', file: 'plan.md' })).toEqual({
        node: '-2',
        handle: 'out',
      });
      expect(producerHandle(steps, blocks, new Set(), { step: 99, file: 'x.md' })).toBeNull();
    });
  });
});
