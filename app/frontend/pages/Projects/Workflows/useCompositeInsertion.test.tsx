import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import type { ModuleBlock, Step } from '@/types/generated';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';
import { answerFetch, jsonResponse } from 'test/fetchStub';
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
  const announce = vi.fn();
  const view = renderHook(() =>
    useCompositeInsertion({
      projectId: 7,
      workflowId: 3,
      steps,
      blocks: [composite],
      setSteps,
      announce,
    }),
  );
  return { hook: view, current: () => steps, announce };
}

type RejectionListener = (reason: unknown) => void;
const nodeProcess = (
  globalThis as unknown as {
    process: {
      listeners(event: 'unhandledRejection'): RejectionListener[];
      on(event: 'unhandledRejection', listener: RejectionListener): void;
      removeAllListeners(event: 'unhandledRejection'): void;
    };
  }
).process;

/** Runs `body` with unhandled rejections collected instead of failing the run, and returns them. */
async function collectRejections(body: (rejections: unknown[]) => Promise<void>) {
  const rejections: unknown[] = [];
  const runner = nodeProcess.listeners('unhandledRejection');
  nodeProcess.removeAllListeners('unhandledRejection');
  nodeProcess.on('unhandledRejection', (reason) => rejections.push(reason));
  try {
    await body(rejections);
  } finally {
    nodeProcess.removeAllListeners('unhandledRejection');
    runner.forEach((listener) => nodeProcess.on('unhandledRejection', listener));
  }
  return rejections;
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

  it('calls then with the inserted steps', async () => {
    answerFetch({ [EXPAND]: serverExpansion });
    const { hook, current } = setup();
    const then = vi.fn();

    act(() => hook.result.current.start(composite, { x: 0, y: 0 }, null, { then }));

    await waitFor(() => expect(then).toHaveBeenCalledTimes(1));
    expect(then).toHaveBeenCalledWith(current());
    expect(current().map((s) => s.composite?.instance)).toEqual([INSTANCE, INSTANCE]);
  });

  it('reports the insertion as made when then throws', async () => {
    answerFetch({ [EXPAND]: serverExpansion });
    const { hook, current, announce } = setup();
    const onCancel = vi.fn();
    const then = () => {
      throw new Error('caller failed');
    };

    const rejections = await collectRejections(async (seen) => {
      act(() => hook.result.current.start(composite, { x: 0, y: 0 }, null, { then, onCancel }));
      await waitFor(() => expect(seen).toHaveLength(1));
    });

    expect(rejections).toEqual([new Error('caller failed')]);
    expect(current()).toHaveLength(2);
    expect(announce).toHaveBeenCalledWith('Flow inserted as 2 steps');
    expect(onCancel).not.toHaveBeenCalled();
  });

  it('tells the caller when the expansion fails', async () => {
    answerFetch({ [EXPAND]: jsonResponse({ error: 'Unknown block' }, 422) });
    const { hook, current } = setup();
    const then = vi.fn();
    const onCancel = vi.fn();

    act(() => hook.result.current.start(composite, null, null, { then, onCancel }));

    await waitFor(() => expect(onCancel).toHaveBeenCalledTimes(1));
    expect(then).not.toHaveBeenCalled();
    expect(current()).toEqual([]);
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

    type StartOptions = Parameters<ReturnType<typeof useCompositeInsertion>['start']>[3];

    function Host({ steps, block = flow, options }: { steps: Step[]; block?: ModuleBlock; options?: StartOptions }) {
      const { start, dialog } = useCompositeInsertion({
        projectId: 7,
        workflowId: 3,
        steps,
        blocks: [block, fetchBlock],
        startOutputs,
        setSteps: vi.fn(),
        announce: vi.fn(),
      });
      return (
        <>
          <button onClick={() => start(block, null, null, options)}>Insert flow</button>
          {dialog}
        </>
      );
    }

    const insertWith = async (steps: Step[], block?: ModuleBlock, options?: StartOptions) => {
      const requests: { bindings: unknown }[] = [];
      answerFetch({
        [EXPAND]: (init?: RequestInit) => {
          requests.push(JSON.parse(String(init?.body)) as { bindings: unknown });
          return { instance: INSTANCE, warnings: [], unbound: [], steps: [] };
        },
      });
      renderPage(<Host steps={steps} block={block} options={options} />);
      await userEvent.click(screen.getByRole('button', { name: 'Insert flow' }));
      return requests;
    };

    const twoInputs = buildCompositeBlock(
      { ports: { in: { invoice: 'string', customer: 'string' }, out: { sent: 'string' } } },
      {
        ports: {
          in: {
            invoice: { type: 'string', description: null, targets: [], consumers: [], wholeArgument: true },
            customer: { type: 'string', description: null, targets: [], consumers: [], wholeArgument: true },
          },
          out: {},
        },
      },
    );

    it('expands at once when the preset covers every input', async () => {
      const requests = await insertWith([], flow, { preset: { invoice: { context: 'webhook.body' } } });

      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({ invoice: { context: 'webhook.body' } });
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    });

    it('sends only the preset sources the block has inputs for', async () => {
      const requests = await insertWith([], flow, {
        preset: { invoice: { context: 'webhook.body' }, topic: { context: 'webhook.body' } },
      });

      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({ invoice: { context: 'webhook.body' } });
    });

    it('opens the dialog with the preset chosen when some inputs are left', async () => {
      const requests = await insertWith([], twoInputs, { preset: { invoice: { context: 'webhook.body' } } });

      expect(await screen.findByRole('combobox', { name: 'invoice' })).toHaveValue('Start: Webhook body (string)');
      expect(requests).toHaveLength(0);
      await userEvent.type(screen.getByRole('textbox', { name: 'customer value' }), 'ACME');
      await userEvent.click(screen.getByRole('button', { name: 'Insert' }));
      await waitFor(() => expect(requests).toHaveLength(1));
      expect(requests[0].bindings).toEqual({ invoice: { context: 'webhook.body' }, customer: { literal: 'ACME' } });
    });

    it('tells the caller when the dialog is closed without inserting', async () => {
      const then = vi.fn();
      const onCancel = vi.fn();
      const requests = await insertWith([], flow, { then, onCancel });

      await screen.findByRole('dialog');
      await userEvent.keyboard('{Escape}');

      await waitFor(() => expect(onCancel).toHaveBeenCalledTimes(1));
      expect(then).not.toHaveBeenCalled();
      expect(requests).toHaveLength(0);
    });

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
