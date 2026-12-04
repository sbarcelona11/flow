import { describe, expect, it } from 'vitest';

import type { Step } from '@/types/generated';
import { buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';

import {
  bindingsOf,
  clipToBytes,
  isLegacyInstance,
  portBindingsPayload,
  producerHandle,
  sourceGroups,
  withoutBindingsTo,
  withFieldLiteral,
  withoutStoredBinding,
  withStoredBinding,
} from './portBindings';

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

  describe('stored bindings', () => {
    const OTHER = '22222222-2222-4222-8222-222222222222';
    const flow = buildCompositeBlock();
    const twoPorts = buildCompositeBlock(
      { key: 'local/two@1', ports: { in: { a: 'string', b: 'string' }, out: {} } },
      {
        ports: {
          in: {
            a: { type: 'string', description: null, targets: [], consumers: ['send_invoice'], wholeArgument: false },
            b: { type: 'string', description: null, targets: [], consumers: ['send_invoice'], wholeArgument: false },
          },
          out: {},
        },
      },
    );
    const out = { step: 1, file: 'rows.json' };
    const stored = (patch: Partial<Step> = {}) => [
      buildStep({ id: 1, position: 1 }),
      member(2, 'summarise', { dependsOnStepIds: [1].slice(0, 0), portBindings: {} }),
      member(3, 'send_invoice', { dependsOnStepIds: [2], portBindings: {}, ...patch }),
      buildStep({ id: 4, position: 4, dependsOnStepIds: [3] }),
    ];
    const bound = (steps: Step[]) => steps.filter((s) => s.composite).map((s) => s.portBindings);

    it('binding writes the same map on every member and the anchored dependency', () => {
      const next = withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { output: out }) as Step[];

      const entry = { invoice: { output: out, creates_dependency: true } };
      expect(bound(next)).toEqual([entry, entry]);
      expect(next.find((s) => s.id === 3)?.dependsOnStepIds).toEqual([2, 1]);
      expect(next.find((s) => s.id === 2)?.dependsOnStepIds).toEqual([]);
    });

    it('names a producer still to be saved by its draft key, so it is found again', () => {
      const draft = buildStep({ id: -4, position: 4 });
      const next = withStoredBinding([...stored(), draft], [flow], INSTANCE, 'invoice', {
        output: { step: -4, file: 'rows.json' },
      }) as Step[];

      expect(bindingsOf(next.filter((s) => s.composite))?.invoice.output).toEqual({ step: 'new-4', file: 'rows.json' });
      expect(next.find((s) => s.id === 3)?.dependsOnStepIds).toContain(-4);
      expect(bound(withoutBindingsTo(next, [flow], -4))).toEqual([{}, {}]);
    });

    it("a binding into a revising approval's producer depends on the approval", () => {
      const agent = buildStep({
        id: 10,
        position: 10,
        composite: { ref: 'local/other@1', instance: OTHER, node: 'draft' },
        portBindings: {},
      });
      const approval = buildStep({
        id: 11,
        position: 11,
        kind: 'approval',
        kindConfig: { maxRevisions: 2 },
        dependsOnStepIds: [10],
        composite: { ref: 'local/other@1', instance: OTHER, node: 'review' },
        portBindings: {},
      });

      const next = withStoredBinding([...stored(), agent, approval], [flow], INSTANCE, 'invoice', {
        output: { step: 10, file: 'draft.md' },
      }) as Step[];

      expect(next.find((s) => s.id === 3)?.dependsOnStepIds).toEqual([2, 11]);
    });

    it('removing a binding drops only the dependency it created', () => {
      const withBinding = withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { output: out }) as Step[];
      const next = withoutStoredBinding(withBinding, [flow], INSTANCE, 'invoice');

      expect(bound(next)).toEqual([{}, {}]);
      expect(next.find((s) => s.id === 3)?.dependsOnStepIds).toEqual([2]);

      const manual = stored({ dependsOnStepIds: [2, 1] });
      const kept = withStoredBinding(manual, [flow], INSTANCE, 'invoice', { output: out }) as Step[];
      expect(kept[2].portBindings?.invoice.creates_dependency).toBe(false);
      expect(withoutStoredBinding(kept, [flow], INSTANCE, 'invoice')[2].dependsOnStepIds).toEqual([2, 1]);
    });

    it('removing keeps a dependency another binding still needs', () => {
      const steps = stored().map((s) =>
        s.composite ? { ...s, composite: { ...s.composite, ref: 'local/two@1' } } : s,
      );
      const a = withStoredBinding(steps, [twoPorts], INSTANCE, 'a', { output: out }) as Step[];
      const both = withStoredBinding(a, [twoPorts], INSTANCE, 'b', { output: out }) as Step[];

      const next = withoutStoredBinding(both, [twoPorts], INSTANCE, 'a');

      expect(next[2].dependsOnStepIds).toEqual([2, 1]);
      expect(next[2].portBindings).toEqual({ b: { output: out, creates_dependency: true } });
      expect(withoutStoredBinding(next, [twoPorts], INSTANCE, 'b')[2].dependsOnStepIds).toEqual([2]);
    });

    it('never removes a manual dependency on a port with several consumers', () => {
      const wide = buildCompositeBlock(
        { key: 'local/wide@1' },
        {
          ports: {
            in: {
              invoice: {
                type: 'string',
                description: null,
                targets: [],
                consumers: ['summarise', 'send_invoice'],
                wholeArgument: false,
              },
            },
            out: {},
          },
        },
      );
      const steps = stored().map((s) =>
        s.composite
          ? {
              ...s,
              dependsOnStepIds: s.id === 2 ? [1] : s.dependsOnStepIds,
              composite: { ref: 'local/wide@1', instance: INSTANCE, node: s.composite.node },
            }
          : s,
      );

      const next = withStoredBinding(steps, [wide], INSTANCE, 'invoice', { output: out }) as Step[];
      expect(next[2].dependsOnStepIds).toEqual([2, 1]);
      expect(next[1].portBindings?.invoice.creates_dependency).toBe(false);

      const gone = withoutStoredBinding(next, [wide], INSTANCE, 'invoice');
      expect(gone[1].dependsOnStepIds).toEqual([1]);
    });

    it("keeps a dependency the consumer's text still names", () => {
      const withBinding = withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { output: out }) as Step[];
      const named = withBinding.map((s) => (s.id === 3 ? { ...s, instructions: 'Use {{output:1:rows.json}}' } : s));

      expect(withoutStoredBinding(named, [flow], INSTANCE, 'invoice')[2].dependsOnStepIds).toEqual([2, 1]);
    });

    it('re-pointing a port replaces the previous source and its dependency', () => {
      const first = withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { output: out }) as Step[];
      const next = withStoredBinding([...first, buildStep({ id: 5, position: 5 })], [flow], INSTANCE, 'invoice', {
        output: { step: 5, file: 'x.json' },
      }) as Step[];

      expect(next.find((s) => s.id === 3)?.dependsOnStepIds).toEqual([2, 5]);
      expect(bound(next)[0]).toEqual({ invoice: { output: { step: 5, file: 'x.json' }, creates_dependency: true } });
    });

    it('writes a literal on every member without touching dependencies', () => {
      const next = withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { literal: 'INV-1' }) as Step[];

      expect(bound(next)).toEqual([{ invoice: { literal: 'INV-1' } }, { invoice: { literal: 'INV-1' } }]);
      expect(next[2].dependsOnStepIds).toEqual([2]);
    });

    it('refuses a binding that would loop, and a legacy instance', () => {
      expect(
        withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { output: { step: 4, file: 'x.json' } }),
      ).toBeNull();
      const legacy = stored().map((s) => ({ ...s, portBindings: s.composite ? null : s.portBindings }));
      expect(withStoredBinding(legacy, [flow], INSTANCE, 'invoice', { output: out })).toBeNull();
    });

    it('withoutStep drops bindings that read the removed step', () => {
      const withBinding = withStoredBinding(stored(), [flow], INSTANCE, 'invoice', { output: out }) as Step[];

      const next = withoutBindingsTo(withBinding, [flow], 1);

      expect(bound(next)).toEqual([{}, {}]);
      expect(next[2].dependsOnStepIds).toEqual([2]);
    });

    it('drops the bindings that read a member of another instance when that member is removed', () => {
      const other = [
        member(2, 'summarise', { portBindings: {} }),
        member(3, 'send_invoice', { dependsOnStepIds: [2], portBindings: {} }),
      ].map((s) => ({ ...s, composite: s.composite && { ...s.composite, instance: OTHER } }));
      const readers = [
        buildStep({
          id: 10,
          position: 10,
          composite: { ref: 'local/invoice-flow@1', instance: INSTANCE, node: 'summarise' },
          portBindings: {},
        }),
        buildStep({
          id: 11,
          position: 11,
          composite: { ref: 'local/invoice-flow@1', instance: INSTANCE, node: 'send_invoice' },
          portBindings: {},
        }),
      ];
      const bound = withStoredBinding([...other, ...readers], [flow], INSTANCE, 'invoice', {
        output: { step: 3, file: 'sent.json' },
      }) as Step[];

      const next = withoutBindingsTo(bound, [flow], 3);

      expect(next.filter((s) => s.composite?.instance === INSTANCE).map((s) => s.portBindings)).toEqual([{}, {}]);
      expect(next.find((s) => s.id === 11)?.dependsOnStepIds).toEqual([]);
    });

    it('sends the draft key of a step not saved yet', () => {
      expect(
        portBindingsPayload({
          a: { output: { step: -2, file: 'x.md' }, creates_dependency: true },
          b: { output: { step: 7, file: 'y.md' } },
          c: { literal: 'z' },
        }),
      ).toEqual({
        a: { output: { step: 'new-2', file: 'x.md' }, creates_dependency: true },
        b: { output: { step: '7', file: 'y.md' } },
        c: { literal: 'z' },
      });
    });
  });
});

describe('withFieldLiteral', () => {
  const flow = buildCompositeBlock();
  const group = (portBindings: Step['portBindings']) => [
    member(2, 'summarise', { portBindings }),
    member(3, 'send_invoice', { portBindings }),
  ];
  const maps = (steps: Step[] | null) => steps?.map((s) => s.portBindings);

  it('sets, replaces and removes a typed value, clipped to the cap', () => {
    expect(maps(withFieldLiteral(group({}), [flow], INSTANCE, 'invoice', 'INV-7'))).toEqual([
      { invoice: { literal: 'INV-7' } },
      { invoice: { literal: 'INV-7' } },
    ]);
    const typed = group({ invoice: { literal: 'INV-7' } });
    expect(maps(withFieldLiteral(typed, [flow], INSTANCE, 'invoice', 'é'.repeat(3000)))?.[0]).toEqual({
      invoice: { literal: 'é'.repeat(2048) },
    });
    expect(maps(withFieldLiteral(typed, [flow], INSTANCE, 'invoice', undefined))).toEqual([{}, {}]);
  });

  it('refuses a port that reads an output or the Start, and a removal with nothing typed', () => {
    const output = group({ invoice: { output: { step: 1, file: 'rows.json' } } });
    const context = group({ invoice: { context: 'period.day' } });

    expect(withFieldLiteral(output, [flow], INSTANCE, 'invoice', 'INV-7')).toBeNull();
    expect(withFieldLiteral(context, [flow], INSTANCE, 'invoice', 'INV-7')).toBeNull();
    expect(withFieldLiteral(output, [flow], INSTANCE, 'invoice', undefined)).toBeNull();
    expect(withFieldLiteral(group({}), [flow], INSTANCE, 'invoice', undefined)).toBeNull();
  });
});

describe('clipToBytes', () => {
  it('keeps a value within the 4 KB the server accepts and cuts one over it on a character boundary', () => {
    expect(clipToBytes('abc')).toBe('abc');
    expect(clipToBytes('a'.repeat(5000))).toHaveLength(4096);
    const clipped = clipToBytes('é'.repeat(3000));
    expect(clipped).toHaveLength(2048);
    expect(new TextEncoder().encode(clipped).length).toBeLessThanOrEqual(4096);
  });
});

describe('sourceGroups', () => {
  const earlier = [{ value: 'out:1:a.txt', label: 'Draft: a.txt' }];
  const start = [{ value: 'ctx:input.x', label: 'Start: X' }];

  it('lists the groups that have options, in the order earlier steps then Start', () => {
    expect(sourceGroups(earlier, start)).toEqual([
      { group: 'Earlier steps', items: earlier },
      { group: 'Start', items: start },
    ]);
    expect(sourceGroups([], start)).toEqual([{ group: 'Start', items: start }]);
    expect(sourceGroups([], [])).toEqual([]);
  });
});
