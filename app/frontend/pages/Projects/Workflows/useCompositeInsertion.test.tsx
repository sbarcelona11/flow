import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import type { Step } from '@/types/generated';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';
import { answerFetch } from 'test/fetchStub';
import { act, renderHook, renderPage, screen, userEvent, waitFor } from 'test/renderPage';

import type { StartOutput } from './canvas/useStartOutputs';
import { useCompositeInsertion } from './useCompositeInsertion';

const EXPAND = 'POST /api/v1/projects/7/blocks/expand';
const INSTANCE = '11111111-1111-4111-8111-111111111111';

const composite = buildBlock({
  key: 'local/flow@1',
  label: 'Flow',
  executor: 'composite',
  target: null,
  ports: { in: {}, out: {} },
  composite: { ports: { in: {}, out: {} }, steps: [] },
});

/** What the server answers: the layout starts at `at`, one column every 320. */
const serverExpansion = (init?: RequestInit) => {
  const body = JSON.parse(String(init?.body)) as { at?: { x: number; y: number } };
  const at = body.at ?? { x: 0, y: 0 };
  return {
    instance: INSTANCE,
    warnings: [],
    unbound: [],
    steps: [
      {
        key: 'new-1',
        name: 'Summarise',
        kind: 'agent',
        canvas_position: { x: at.x, y: at.y },
        composite: { ref: 'local/flow@1', instance: INSTANCE, node: 'summarise' },
      },
      {
        key: 'new-2',
        name: 'Send',
        kind: 'agent',
        depends_on_step_ids: ['new-1'],
        canvas_position: { x: at.x + 320, y: at.y },
        composite: { ref: 'local/flow@1', instance: INSTANCE, node: 'send' },
      },
    ],
  };
};

function setup(initial: Step[] = []) {
  let steps = initial;
  const setSteps = vi.fn((updater: (prev: Step[]) => Step[]) => {
    steps = updater(steps);
  });
  const view = renderHook(() =>
    useCompositeInsertion({
      projectId: 7,
      workflowId: 3,
      steps,
      blocks: [composite],
      setSteps,
      announce: vi.fn(),
    }),
  );
  return { hook: view, current: () => steps };
}

describe('Projects/Workflows/useCompositeInsertion', () => {
  it('lands the steps at the canvas position once, not at twice the offset', async () => {
    answerFetch({ [EXPAND]: serverExpansion });
    const { hook, current } = setup();

    act(() => hook.result.current.start(composite, { x: 400, y: 200 }));

    await waitFor(() => expect(current()).toHaveLength(2));
    expect(current().map((s) => s.canvasPosition)).toEqual([
      { x: 400, y: 200 },
      { x: 720, y: 200 },
    ]);
  });

  it('gives two insertions started before a render different draft ids', async () => {
    answerFetch({ [EXPAND]: serverExpansion });
    const { hook, current } = setup();

    act(() => {
      hook.result.current.start(composite, { x: 0, y: 0 });
      hook.result.current.start(composite, { x: 0, y: 400 });
    });

    await waitFor(() => expect(current()).toHaveLength(4));
    expect(new Set(current().map((s) => s.id)).size).toBe(4);
  });

  it('makes the first steps of the block run after the step the insertion was made from', async () => {
    answerFetch({ [EXPAND]: serverExpansion });
    const { hook, current } = setup([buildStep({ id: 5, position: 1 })]);

    act(() => hook.result.current.start(composite, { x: 0, y: 0 }, 5));

    await waitFor(() => expect(current()).toHaveLength(3));
    const [, first, second] = current();
    expect(first.dependsOnStepIds).toEqual([5]);
    expect(second.dependsOnStepIds).toEqual([first.id]);
  });

  it('sends structured bindings and asks the server to store them', async () => {
    const requests: Record<string, unknown>[] = [];
    answerFetch({
      [EXPAND]: (init?: RequestInit) => {
        requests.push(JSON.parse(String(init?.body)) as Record<string, unknown>);
        return { ...serverExpansion(init), steps: [] };
      },
    });
    const { hook } = setup([buildStep({ id: -3, position: 1 })]);

    act(() => hook.result.current.start(composite, null));

    await waitFor(() => expect(requests).toHaveLength(1));
    expect(requests[0]).toEqual({
      ref: 'local/flow@1',
      bindings: {},
      storeBindings: true,
      workflowId: 3,
      firstIndex: 4,
    });
  });

  describe('the connect dialog', () => {
    const flow = buildCompositeBlock();
    const startOutputs: StartOutput[] = [
      { key: 'webhook.body', type: 'string', label: 'Webhook body', triggers: ['webhook'] },
    ];
    const fetchRows = buildStep({
      id: 1,
      name: 'Fetch rows',
      kind: 'action',
      kindConfig: { block: 'local/fetch@1', arguments: {} },
      outputAssetSpecs: [{ name: 'rows.json', assetType: 'file', required: true, namePattern: null }],
    });
    const fetchBlock = buildBlock({ key: 'local/fetch@1', ports: { in: {}, out: { rows: 'string' } } });
    const draftProducer = { ...fetchRows, id: -2, name: 'Draft rows' };

    function Host({ steps }: { steps: Step[] }) {
      const { start, dialog } = useCompositeInsertion({
        projectId: 7,
        workflowId: 3,
        steps,
        blocks: [flow, fetchBlock],
        startOutputs,
        setSteps: vi.fn(),
        announce: vi.fn(),
      });
      return (
        <>
          <button onClick={() => start(flow, null)}>Insert flow</button>
          {dialog}
        </>
      );
    }

    const insertWith = async (steps: Step[]) => {
      const requests: { bindings: unknown }[] = [];
      answerFetch({
        [EXPAND]: (init?: RequestInit) => {
          requests.push(JSON.parse(String(init?.body)) as { bindings: unknown });
          return { instance: INSTANCE, warnings: [], unbound: [], steps: [] };
        },
      });
      renderPage(<Host steps={steps} />);
      await userEvent.click(screen.getByRole('button', { name: 'Insert flow' }));
      return requests;
    };

    it('writes an output source for a saved step and one for a draft step by its key', async () => {
      const saved = await insertWith([fetchRows]);
      await userEvent.click(await screen.findByRole('combobox', { name: 'invoice' }));
      await userEvent.click(await screen.findByRole('option', { name: 'Fetch rows: rows (string)' }));
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));
      await waitFor(() => expect(saved).toHaveLength(1));
      expect(saved[0].bindings).toEqual({ invoice: { output: { step: 1, file: 'rows.json' } } });
    });

    it('names a draft step by its draft key', async () => {
      const requests = await insertWith([draftProducer]);
      await userEvent.click(await screen.findByRole('combobox', { name: 'invoice' }));
      await userEvent.click(await screen.findByRole('option', { name: 'Draft rows: rows (string)' }));
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));
      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({ invoice: { output: { step: 'new-2', file: 'rows.json' } } });
    });

    it('writes a context source for a Start output', async () => {
      const requests = await insertWith([]);
      await userEvent.click(await screen.findByRole('combobox', { name: 'invoice' }));
      await userEvent.click(await screen.findByRole('option', { name: 'Start: Webhook body (string)' }));
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));
      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({ invoice: { context: 'webhook.body' } });
    });

    it('writes the literal a person types, and leaves an empty port unbound', async () => {
      const requests = await insertWith([]);
      await userEvent.type(await screen.findByRole('textbox', { name: 'invoice value' }), 'INV-1');
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));
      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({ invoice: { literal: 'INV-1' } });
    });

    it('sends no binding for a port left empty', async () => {
      const requests = await insertWith([]);
      await userEvent.click(await screen.findByRole('button', { name: 'Insert' }));
      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({});
    });
  });
});
