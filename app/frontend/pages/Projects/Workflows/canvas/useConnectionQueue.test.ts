import { describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { buildStep } from 'test/factories/step';
import { act, renderHook } from 'test/renderPage';

import { groupNodeId } from '../composites';

import { type Made, useConnectionQueue } from './useConnectionQueue';

const INSTANCE = '11111111-1111-4111-8111-111111111111';
const producer = buildStep({ id: 1, position: 1 });

const toNew = (made: Made) => ({
  source: '1',
  sourceHandle: 'out:rows',
  target: made.kind === 'step' ? String(made.stepId) : groupNodeId(made.instance),
  targetHandle: 'in:row',
});

function setup() {
  const apply = vi.fn();
  const view = renderHook(({ steps }: { steps: Step[] }) => useConnectionQueue(steps, apply), {
    initialProps: { steps: [producer] },
  });
  return { apply, view };
}

describe('Projects/Workflows/canvas/useConnectionQueue', () => {
  it('connects a queued port to the new step once it is in the draft', () => {
    const { apply, view } = setup();

    act(() => view.result.current.queueConnection({ kind: 'step', stepId: -1 }, toNew));
    expect(apply).not.toHaveBeenCalled();

    view.rerender({ steps: [producer, buildStep({ id: -1, position: 2 })] });
    expect(apply).toHaveBeenCalledExactlyOnceWith(toNew({ kind: 'step', stepId: -1 }));

    view.rerender({ steps: [producer, buildStep({ id: -1, position: 2, name: 'Renamed' })] });
    expect(apply).toHaveBeenCalledTimes(1);
  });

  it('connects at once when the step is already in the draft', () => {
    const { apply, view } = setup();

    act(() => view.result.current.queueConnection({ kind: 'step', stepId: 1 }, toNew));

    expect(apply).toHaveBeenCalledExactlyOnceWith(toNew({ kind: 'step', stepId: 1 }));
  });

  it('keeps a group queued until its instance has steps', () => {
    const { apply, view } = setup();
    const made: Made = { kind: 'group', instance: INSTANCE };

    act(() => view.result.current.queueConnection(made, toNew));
    view.rerender({ steps: [producer, buildStep({ id: -1, position: 2 })] });
    expect(apply).not.toHaveBeenCalled();

    const member = buildStep({
      id: -2,
      position: 3,
      composite: { ref: 'local/flow@1', instance: INSTANCE, node: 'a' },
    });
    view.rerender({ steps: [producer, member] });
    expect(apply).toHaveBeenCalledExactlyOnceWith(toNew(made));
  });

  it('applies each of two quick drops to its own node', () => {
    const { apply, view } = setup();

    act(() => {
      view.result.current.queueConnection({ kind: 'step', stepId: -1 }, toNew);
      view.result.current.queueConnection({ kind: 'step', stepId: -2 }, toNew);
    });
    view.rerender({ steps: [producer, buildStep({ id: -2, position: 3 })] });
    expect(apply.mock.calls).toEqual([[toNew({ kind: 'step', stepId: -2 })]]);

    view.rerender({ steps: [producer, buildStep({ id: -2, position: 3 }), buildStep({ id: -1, position: 2 })] });
    expect(apply.mock.calls).toEqual([[toNew({ kind: 'step', stepId: -2 })], [toNew({ kind: 'step', stepId: -1 })]]);
  });
});
