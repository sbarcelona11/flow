import { describe, expect, it } from 'vitest';

import type { ActionTarget, Step, Workflow } from '@/types/generated';
import { buildBlock, buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildStep } from 'test/factories/step';

import {
  aggregatePayload,
  defaultOutputName,
  draftBlockStep,
  draftCompositeSteps,
  draftDataStep,
  draftStep,
  draftSubStep,
  isForEach,
  newForEachStep,
  pinAll,
  pruneBranches,
  snapshotOf,
  ungroup,
  withBranchChoice,
  runWorkflowOutputSpecs,
  withKind,
  withBranchDependency,
  withDependency,
  withoutBranchDependency,
  withoutDependency,
  withoutOrphanBranches,
  withApprovalBefore,
  withoutStep,
  withStepField,
  withTransformFormat,
  withPositions,
  withProvenance,
} from './builderDraft';
import type { Expansion } from './composites';
import { dataFlowKey } from './useWorkflowIssues';

const workflow = {
  id: 3,
  name: 'Release',
  description: null,
  runnerId: null,
  inheritAllProjectResources: false,
  baseToolIds: [],
  baseSkillIds: [],
  baseMCPServerIds: [],
  baseAssetIds: [],
  baseRepositoryIds: [],
  baseConfigItemIds: [],
} as unknown as Workflow;

const chain = () => [
  buildStep({ id: 1, position: 1 }),
  buildStep({ id: 2, position: 2, dependsOnStepIds: [1] }),
  buildStep({ id: 3, position: 3, dependsOnStepIds: [2] }),
];

describe('canvas position in the draft', () => {
  it('a new draft step has no position', () => {
    expect(draftStep([], 'A').canvasPosition).toBeNull();
  });

  it('the payload sends each step position unchanged, and null for auto-layout', () => {
    const steps = [buildStep({ id: 1, canvasPosition: { x: 10, y: -20 } }), buildStep({ id: 2, position: 2 })];
    const payload = aggregatePayload(workflow, steps);
    expect(payload.steps.map((s) => s.canvasPosition)).toEqual([{ x: 10, y: -20 }, null]);
  });

  it('the payload sends whole numbers', () => {
    const payload = aggregatePayload(workflow, [buildStep({ canvasPosition: { x: -0.5, y: 10.6 } })]);
    expect(payload.steps[0].canvasPosition).toEqual({ x: -0, y: 11 });
  });

  it('moving a step changes the snapshot but not the data-flow key', () => {
    const steps = chain();
    const moved = withPositions(steps, new Map([[2, { x: 5, y: 6 }]]));
    expect(snapshotOf(workflow, moved)).not.toBe(snapshotOf(workflow, steps));
    expect(dataFlowKey(workflow, moved)).toBe(dataFlowKey(workflow, steps));
  });
});

describe('budget caps in the draft', () => {
  it('sends the step and workflow caps as integer cents, null when none', () => {
    const payload = aggregatePayload({ ...workflow, budgetCents: 500 }, [
      buildStep({ id: 1, kind: 'agent', budgetCents: 150 }),
      buildStep({ id: 2, position: 2, kind: 'action', budgetCents: null }),
    ]);
    expect(payload.budgetCents).toBe(500);
    expect(payload.steps.map((s) => s.budgetCents)).toEqual([150, null]);
  });

  it('never sends NaN, a fraction or an out-of-range value, and no cap for control steps', () => {
    const payload = aggregatePayload({ ...workflow, budgetCents: NaN }, [
      buildStep({ id: 1, budgetCents: 150.4 }),
      buildStep({ id: 2, position: 2, budgetCents: 2_000_000 }),
      buildStep({ id: 3, position: 3, kind: 'approval', budgetCents: 100 }),
    ]);
    expect(payload.budgetCents).toBeNull();
    expect(payload.steps.map((s) => s.budgetCents)).toEqual([150, null, null]);
  });

  it('editing a cap changes the snapshot and the data-flow key', () => {
    const steps = chain();
    const capped = steps.map((s) => (s.id === 2 ? { ...s, budgetCents: 100 } : s));
    expect(snapshotOf(workflow, capped)).not.toBe(snapshotOf(workflow, steps));
    expect(dataFlowKey(workflow, capped)).not.toBe(dataFlowKey(workflow, steps));
    expect(snapshotOf({ ...workflow, budgetCents: 100 }, steps)).not.toBe(snapshotOf(workflow, steps));
    expect(dataFlowKey({ ...workflow, budgetCents: 100 }, steps)).not.toBe(dataFlowKey(workflow, steps));
  });
});

describe('run inputs in the draft', () => {
  it('sends run inputs in the config', () => {
    const runInputs = [{ name: 'since', label: 'Since', type: 'aixle/date@1' as const, required: true }];
    expect(aggregatePayload({ ...workflow, runInputs }, []).config.inputs).toEqual(runInputs);
  });
});

describe('withDependency', () => {
  it('adds the dependency', () => {
    const next = withDependency(chain(), 3, 1);
    expect(next?.find((s) => s.id === 3)?.dependsOnStepIds).toEqual([2, 1]);
  });

  it('refuses itself, an existing dependency and a cycle', () => {
    expect(withDependency(chain(), 2, 2)).toBeNull();
    expect(withDependency(chain(), 2, 1)).toBeNull();
    expect(withDependency(chain(), 1, 3)).toBeNull();
  });

  it('keeps the identity of the other steps', () => {
    const steps = chain();
    const next = withDependency(steps, 3, 1) ?? [];
    expect(next[0]).toBe(steps[0]);
    expect(next[1]).toBe(steps[1]);
  });
});

describe('withoutDependency', () => {
  it('removes the dependency and keeps the other steps', () => {
    const steps = chain();
    const next = withoutDependency(steps, 3, 2);
    expect(next[2].dependsOnStepIds).toEqual([]);
    expect(next[0]).toBe(steps[0]);
    expect(next[1]).toBe(steps[1]);
  });
});

describe('withoutStep', () => {
  it('drops the step and every dependency on it', () => {
    const next = withoutStep(chain(), 2);
    expect(next.map((s) => s.id)).toEqual([1, 3]);
    expect(next[1].dependsOnStepIds).toEqual([]);
  });

  it('removes every argument that reads an output of the removed step, nested or inline, and no other', () => {
    const consumer = buildStep({
      id: 3,
      position: 3,
      dependsOnStepIds: [1, 2],
      kind: 'action',
      kindConfig: {
        arguments: {
          whole: '{{output:1:rows.json}}',
          inline: 'see {{output:1:rows.json}} above',
          nested: { list: ['x', '{{output:1:rows.json}}'] },
          other: '{{output:2:rows.json}}',
          plain: 'text',
        },
      },
    });
    const next = withoutStep([buildStep({ id: 1 }), buildStep({ id: 2, position: 2 }), consumer], 1);
    expect(next[1].kindConfig.arguments).toEqual({ other: '{{output:2:rows.json}}', plain: 'text' });
    expect(next[1].dependsOnStepIds).toEqual([2]);
  });

  it('matches an unsaved step by its draft key', () => {
    const consumer = buildStep({
      id: -2,
      kind: 'action',
      kindConfig: { arguments: { a: '{{output:new-1:rows.json}}' } },
    });
    expect(withoutStep([buildStep({ id: -1 }), consumer], -1)[0].kindConfig.arguments).toEqual({});
  });
});

describe('branch edges in the draft', () => {
  const branching = () => [
    buildStep({ id: 1, name: 'Check' }),
    buildStep({ id: -2, position: 2, dependsOnStepIds: [1], branchDependencies: { '1': 'then' } }),
    buildStep({ id: 3, position: 3, dependsOnStepIds: [1, 2], branchDependencies: { '1': 'else' } }),
  ];

  it('sends branch_dependencies with the keys the Save uses for dependencies', () => {
    const steps = aggregatePayload(workflow, [
      buildStep({ id: 1 }),
      buildStep({ id: -2, position: 2, dependsOnStepIds: [1], branchDependencies: { '1': 'then' } }),
      buildStep({ id: 3, position: 3, dependsOnStepIds: [-2], branchDependencies: { '-2': 'else' } }),
    ]).steps;
    expect(steps.map((s) => s.branchDependencies)).toEqual([null, { '1': 'then' }, { 'new-2': 'else' }]);
  });

  it('removing a dependency removes its branch edge and keeps the others', () => {
    const steps = [
      buildStep({ id: 1 }),
      buildStep({ id: 2, position: 2 }),
      buildStep({ id: 3, position: 3, dependsOnStepIds: [1, 2], branchDependencies: { '1': 'then', '2': 'else' } }),
    ];
    expect(withoutDependency(steps, 3, 1)[2].branchDependencies).toEqual({ '2': 'else' });
    expect(withoutDependency(withoutDependency(steps, 3, 1), 3, 2)[2].branchDependencies).toBeNull();
  });

  it('removes an edge whose key has leading zeros', () => {
    const steps = [
      buildStep({ id: 1 }),
      buildStep({ id: 3, position: 3, dependsOnStepIds: [1], branchDependencies: { '01': 'then' } }),
    ];
    expect(withoutDependency(steps, 3, 1)[1].branchDependencies).toBeNull();
  });

  it('removing a step removes the branch edges from it', () => {
    const next = withoutStep(branching(), 1);
    expect(next.map((s) => s.branchDependencies)).toEqual([null, null]);
  });

  it('an approval put before a step on a branch runs on that branch', () => {
    const result = withApprovalBefore(branching(), 3);
    expect(result?.approval.branchDependencies).toEqual({ '1': 'else' });
  });
});

describe('port bindings in the draft', () => {
  const INSTANCE = '11111111-1111-4111-8111-111111111111';

  it('sends port bindings with draft keys', () => {
    const map = { invoice: { output: { step: -2, file: 'rows.json' }, creates_dependency: true } };
    const steps = [
      buildStep({ id: -2, position: 1 }),
      buildStep({
        id: 5,
        position: 2,
        composite: { ref: 'local/x@1', instance: INSTANCE, node: 'a' },
        portBindings: map,
      }),
      buildStep({ id: 6, position: 3 }),
    ];

    const payload = aggregatePayload(workflow, steps);

    expect(payload.steps[1].portBindings).toEqual({
      invoice: { output: { step: 'new-2', file: 'rows.json' }, creates_dependency: true },
    });
    expect(payload.steps[2].portBindings).toBeNull();
    expect(steps[1].portBindings).toBe(map);
  });

  it('changes the data-flow key when a binding changes', () => {
    const base = [
      buildStep({ id: 1, composite: { ref: 'local/x@1', instance: INSTANCE, node: 'a' }, portBindings: {} }),
    ];
    const literal = [{ ...base[0], portBindings: { invoice: { literal: 'x' } } }];

    expect(dataFlowKey(workflow, literal)).not.toBe(dataFlowKey(workflow, base));
  });

  it('withoutStep drops the bindings that read the removed step and the dependency they created', () => {
    const flow = buildCompositeBlock();
    const member = (id: number, node: string, patch: Partial<Step>) =>
      buildStep({ id, position: id, composite: { ref: flow.key, instance: INSTANCE, node }, ...patch });
    const entry = { invoice: { output: { step: 1, file: 'rows.json' }, creates_dependency: true } };
    const steps = [
      buildStep({ id: 1 }),
      member(2, 'summarise', { portBindings: entry }),
      member(3, 'send_invoice', { dependsOnStepIds: [2, 1], portBindings: entry }),
    ];

    const next = withoutStep(steps, 1, [flow]);

    expect(next.map((s) => s.portBindings)).toEqual([{}, {}]);
    expect(next[1].dependsOnStepIds).toEqual([2]);
  });
});

describe('dataFlowKey and arguments', () => {
  it('changes when a binding is written or removed, even with the dependency already present', () => {
    const steps = [
      buildStep({ id: 1, kind: 'action' }),
      buildStep({ id: 2, position: 2, kind: 'action', dependsOnStepIds: [1], kindConfig: { arguments: {} } }),
    ];
    const bound = steps.map((s) =>
      s.id === 2 ? { ...s, kindConfig: { arguments: { q: '{{output:1:rows.json}}' } } } : s,
    );
    expect(dataFlowKey(workflow, bound)).not.toBe(dataFlowKey(workflow, steps));
    const unbound = bound.map((s) => (s.id === 2 ? { ...s, kindConfig: { arguments: {} } } : s));
    expect(dataFlowKey(workflow, unbound)).toBe(dataFlowKey(workflow, steps));
  });
});

describe('withPositions', () => {
  it('sets positions and keeps the identity of steps that did not move', () => {
    const steps = [buildStep({ id: 1, canvasPosition: { x: 1, y: 1 } }), buildStep({ id: 2, position: 2 })];
    const next = withPositions(
      steps,
      new Map([
        [1, { x: 1, y: 1 }],
        [2, { x: 7, y: 8 }],
      ]),
    );
    expect(next[0]).toBe(steps[0]);
    expect(next[1].canvasPosition).toEqual({ x: 7, y: 8 });
  });
});

describe('pinAll', () => {
  it('pins steps without a position and leaves stored positions alone', () => {
    const steps = [buildStep({ id: 1, canvasPosition: { x: 1, y: 1 } }), buildStep({ id: 2, position: 2 })];
    const next = pinAll(
      steps,
      new Map([
        [1, { x: 99, y: 99 }],
        [2, { x: 7, y: 8 }],
      ]),
    );
    expect(next[0]).toBe(steps[0]);
    expect(next[1].canvasPosition).toEqual({ x: 7, y: 8 });
  });

  it('the payload puts whole numbers on the wire', () => {
    const payload = aggregatePayload(workflow, [buildStep({ canvasPosition: { x: -0.5, y: 10.6 } })]);
    expect(JSON.parse(JSON.stringify(payload.steps[0].canvasPosition))).toEqual({ x: 0, y: 11 });
  });

  it('keeps stored and pinned positions inside the bound the server accepts', () => {
    const steps = [buildStep({ id: 1 }), buildStep({ id: 2, position: 2 })];
    const far = new Map([
      [1, { x: 250_000, y: -250_000 }],
      [2, { x: 5, y: 6 }],
    ]);
    expect(withPositions(steps, far)[0].canvasPosition).toEqual({ x: 100_000, y: -100_000 });
    expect(pinAll(steps, far)[0].canvasPosition).toEqual({ x: 100_000, y: -100_000 });
  });
});

describe('what the data-flow check re-reads', () => {
  it('changes when a step is pinned to another runtime, which the budget warning depends on', () => {
    const steps = [buildStep({ id: 1, kind: 'agent', budgetCents: 100, requiredAgentRuntime: 'claude_code' })];
    const pinned = [{ ...steps[0], requiredAgentRuntime: 'codex' }];

    expect(dataFlowKey(workflow, pinned)).not.toBe(dataFlowKey(workflow, steps));
  });
});

describe('composite blocks in the draft', () => {
  const INSTANCE = '11111111-1111-4111-8111-111111111111';
  const expansion = (): Expansion => ({
    instance: INSTANCE,
    warnings: [],
    unbound: [],
    steps: [
      {
        key: 'new-1',
        name: 'Summarise',
        kind: 'agent',
        instructions: 'Summarise {{output:7:invoice.json}}',
        depends_on_step_ids: [7],
        canvas_position: { x: 0, y: 0 },
        composite: { ref: 'local/flow@1', instance: INSTANCE, node: 'summarise' },
        budget_cents: 40,
        sub_steps: [{ name: 'Check totals', instructions: 'see {{step:new-1}}' }],
        output_asset_specs: [{ name: 'summary.md', asset_type: 'file', required: true }],
      },
      {
        key: 'new-2',
        name: 'Send',
        kind: 'action',
        kind_config: {
          target: 'rest_operation',
          api_operation_id: 9,
          effect: 'send',
          output_name: 'sent.json',
          arguments: { body: '{{output:new-1:summary.md}}', some_arg: 'x' },
        },
        depends_on_step_ids: ['new-1'],
        canvas_position: { x: 320, y: 0 },
        composite: { ref: 'local/flow@1', instance: INSTANCE, node: 'send' },
      },
    ],
  });
  const existing = [
    buildStep({ id: -1, position: 1 }),
    buildStep({ id: -2, position: 2, subSteps: [{ ...draftSubStep([], buildStep(), 'x'), id: -3 }] }),
  ];

  it('gives the steps draft ids that collide with nothing in the draft, sub-steps included', () => {
    const added = draftCompositeSteps(existing, expansion());

    expect(added.map((s) => s.id)).toEqual([-4, -5]);
    expect(added[0].subSteps[0]).toMatchObject({ id: -6, stepId: -4, name: 'Check totals', position: 1 });
    expect(added.map((s) => s.position)).toEqual([3, 4]);
  });

  it('rewrites keys in dependencies and tokens, and keeps a binding to a step already in the draft', () => {
    const [summarise, send] = draftCompositeSteps(existing, expansion());

    expect(send.dependsOnStepIds).toEqual([summarise.id]);
    expect(send.kindConfig.arguments).toEqual({ body: '{{output:new-4:summary.md}}', some_arg: 'x' });
    expect(summarise.instructions).toBe('Summarise {{output:7:invoice.json}}');
    expect(summarise.dependsOnStepIds).toEqual([7]);
    expect(summarise.subSteps[0].instructions).toBe('see {{step:new-4}}');
  });

  it('draftCompositeSteps keeps the stored map with draft ids', () => {
    const stored = expansion();
    const map = {
      invoice: { output: { step: 7, file: 'invoice.json' }, creates_dependency: true },
      note: { literal: 'hello' },
      when: { context: 'period.week_start' },
      draft: { output: { step: 'new-2', file: 'rows.json' }, creates_dependency: false },
    };
    stored.steps = stored.steps.map((e) => ({ ...e, port_bindings: map }));

    const added = draftCompositeSteps(existing, stored);

    expect(added.map((s) => s.portBindings)).toEqual([map, map]);
    expect(added[0].portBindings).not.toBe(added[1].portBindings);
  });

  it('an expansion without port_bindings gives a legacy step, and an empty map stays empty', () => {
    const legacy = draftCompositeSteps(existing, expansion());
    const none = expansion();
    none.steps = none.steps.map((e) => ({ ...e, port_bindings: {} }));

    expect(legacy.map((s) => s.portBindings)).toEqual([null, null]);
    expect(draftCompositeSteps(existing, none).map((s) => s.portBindings)).toEqual([{}, {}]);
  });

  it('reads a saved producer of a stored binding as its number', () => {
    const stored = expansion();
    stored.steps = stored.steps.map((e) => ({
      ...e,
      port_bindings: { invoice: { output: { step: '7', file: 'invoice.json' } } },
    }));

    expect(draftCompositeSteps(existing, stored)[0].portBindings).toEqual({
      invoice: { output: { step: 7, file: 'invoice.json' } },
    });
  });

  it('makes a step bound to an agent output that a revising approval of its group re-runs wait on the approval', () => {
    const group = { ref: 'aixle/draft-review-approve@1', instance: 'g1', node: 'draft' };
    const draft = [
      buildStep({ id: -1, position: 1, kind: 'agent', composite: group }),
      buildStep({
        id: -2,
        position: 2,
        kind: 'approval',
        dependsOnStepIds: [-1],
        kindConfig: { maxRevisions: 3 },
        composite: { ...group, node: 'review' },
      }),
    ];
    const [summarise] = draftCompositeSteps(draft, {
      instance: INSTANCE,
      warnings: [],
      unbound: [],
      steps: [
        {
          key: 'new-3',
          name: 'Summarize',
          kind: 'agent',
          instructions: 'Summarize {{output:new-1:draft.md}}',
          depends_on_step_ids: ['new-1'],
        },
      ],
    });

    expect(summarise.dependsOnStepIds).toEqual([-2]);
    expect(summarise.instructions).toBe('Summarize {{output:new-1:draft.md}}');
  });

  it('reads the server shape into a draft step and keeps the provenance', () => {
    const [summarise, send] = draftCompositeSteps(existing, expansion());

    expect(send.kindConfig).toMatchObject({
      target: 'rest_operation',
      apiOperationId: 9,
      effect: 'send',
      outputName: 'sent.json',
    });
    expect(Object.keys(send.kindConfig.arguments ?? {})).toEqual(['body', 'some_arg']);
    expect(summarise.outputAssetSpecs).toEqual([{ name: 'summary.md', assetType: 'file', required: true }]);
    expect(summarise.budgetCents).toBe(40);
    expect(send.composite).toEqual({ ref: 'local/flow@1', instance: INSTANCE, node: 'send' });
  });

  it('places the steps from an origin, keeping the layout the server gave, or leaves them unplaced', () => {
    expect(draftCompositeSteps(existing, expansion()).map((s) => s.canvasPosition)).toEqual([null, null]);
    expect(draftCompositeSteps(existing, expansion(), { x: 500.4, y: 40 }).map((s) => s.canvasPosition)).toEqual([
      { x: 500, y: 40 },
      { x: 820, y: 40 },
    ]);
  });

  it('ungroup clears the provenance of one instance and changes nothing else', () => {
    const added = draftCompositeSteps(existing, expansion());
    const other = buildStep({
      id: 90,
      composite: { ref: 'local/x@1', instance: '22222222-2222-4222-8222-222222222222', node: 'a' },
    });
    const steps = [...added, other];

    const result = ungroup(steps, INSTANCE);

    expect(result.map((s) => s.composite?.node ?? null)).toEqual([null, null, 'a']);
    expect(result.map((s) => ({ ...s, composite: null }))).toEqual(steps.map((s) => ({ ...s, composite: null })));
  });

  it('ungroup and a re-marked instance clear the bindings of the steps that lose their mark', () => {
    const bound = { audience: { literal: 'the team' } };
    const steps = [
      buildStep({ id: 1, composite: { ref: 'local/x@1', instance: INSTANCE, node: 'a' }, portBindings: bound }),
      buildStep({ id: 2, composite: { ref: 'local/x@1', instance: INSTANCE, node: 'b' }, portBindings: bound }),
    ];

    expect(ungroup(steps, INSTANCE).map((s) => s.portBindings)).toEqual([null, null]);
    expect(withProvenance(steps, 'local/y@1', 'other', new Map([[1, 'z']])).map((s) => s.portBindings)).toEqual([
      {},
      null,
    ]);
  });

  it('marks existing steps as an instance without creating or changing anything else', () => {
    const result = withProvenance(
      chain(),
      'local/flow@1',
      'u-1',
      new Map([
        [2, 'two'],
        [3, 'three'],
      ]),
    );

    expect(result.map((s) => s.composite?.node ?? null)).toEqual([null, 'two', 'three']);
    expect(result.map((s) => s.id)).toEqual([1, 2, 3]);
  });

  it('lets go of the leftover members of an instance that was only partly picked', () => {
    const grouped = withProvenance(
      chain(),
      'local/old@1',
      'u-old',
      new Map([
        [2, 'a'],
        [3, 'b'],
      ]),
    );

    const result = withProvenance(grouped, 'local/new@1', 'u-new', new Map([[2, 'x']]));

    expect(result.map((s) => s.composite)).toEqual([null, { ref: 'local/new@1', instance: 'u-new', node: 'x' }, null]);
  });

  it('starts a new instance with an empty map on every member and lets a leaving step keep none', () => {
    const old = { audience: { literal: 'the team' } };
    const members = [
      buildStep({ id: 1, composite: { ref: 'local/x@1', instance: INSTANCE, node: 'a' }, portBindings: old }),
      buildStep({ id: 2, composite: { ref: 'local/x@1', instance: INSTANCE, node: 'b' }, portBindings: old }),
      buildStep({ id: 3 }),
    ];

    const result = withProvenance(
      members,
      'local/y@1',
      'other',
      new Map([
        [1, 'z'],
        [3, 'w'],
      ]),
    );

    expect(result.map((s) => s.portBindings)).toEqual([{}, null, {}]);
  });

  it('sends the provenance with a save, and an explicit null once it is cleared', () => {
    const grouped = withProvenance(chain(), 'local/flow@1', 'u-1', new Map([[2, 'two']]));

    expect(aggregatePayload(workflow, grouped).steps.map((s) => s.composite)).toEqual([
      null,
      { ref: 'local/flow@1', instance: 'u-1', node: 'two' },
      null,
    ]);
    expect(aggregatePayload(workflow, ungroup(grouped, 'u-1')).steps.map((s) => s.composite)).toEqual([
      null,
      null,
      null,
    ]);
  });

  it('drafts a read step for each data target', () => {
    const transform = draftDataStep([], 'transform', { x: 1, y: 2 });
    const request = draftDataStep([transform], 'http_request');

    expect(transform).toMatchObject({
      name: 'Transform data',
      kind: 'action',
      canvasPosition: { x: 1, y: 2 },
      kindConfig: {
        target: 'transform',
        expression: '',
        arguments: {},
        effect: 'read',
        outputFormat: 'json',
        outputName: 'result.json',
      },
      outputAssetSpecs: [{ name: 'result.json', assetType: 'file', required: true, namePattern: null }],
    });
    expect(request).toMatchObject({
      name: 'Read a URL',
      kindConfig: {
        target: 'http_request',
        method: 'GET',
        arguments: { url: 'https://' },
        effect: 'read',
        timeoutSeconds: 30,
        maxBytes: 1048576,
        outputName: 'response.json',
      },
      outputAssetSpecs: [{ name: 'response.json', assetType: 'file', required: true, namePattern: null }],
    });
  });
});

describe('an action block in the draft', () => {
  it("names a file block's output after its port and image type", () => {
    const block = buildBlock({ ports: { out: { image: 'aixle/file@1' } }, outputFile: 'image.png' });

    const step = draftBlockStep([], block);

    expect(step.kindConfig.outputName).toBe('image.png');
    expect(step.outputAssetSpecs.map((spec) => spec.name)).toEqual(['image.png']);
  });

  it('keeps the name the server gives a block over a plain operation', () => {
    const block = buildBlock({ ports: { out: { rows: 'aixle/record@1' } }, outputFile: 'rows.json' });

    expect(draftBlockStep([], block).kindConfig.outputName).toBe('rows.json');
  });

  it('falls back to result.json for a block with no output file', () => {
    expect(draftBlockStep([], buildBlock()).kindConfig.outputName).toBe('result.json');
  });
});

describe('the output name an action proposes', () => {
  const target = (patch: Partial<NonNullable<Parameters<typeof defaultOutputName>[0]>>) =>
    ({ async: null, responseFile: null, ...patch }) as Parameters<typeof defaultOutputName>[0];
  const responseFile = (type: string) => ({ contentTypes: [type], maxBytes: 1, aiGenerated: true });

  it('proposes result.png for an image operation, whatever type it declares first', () => {
    expect(defaultOutputName(target({ responseFile: responseFile('image/png') }))).toBe('result.png');
    expect(defaultOutputName(target({ responseFile: responseFile('image/jpeg') }))).toBe('result.jpg');
    expect(defaultOutputName(target({ responseFile: responseFile('image/webp') }))).toBe('result.webp');
  });

  it('reads the response file the server sends and proposes result.json only without one', () => {
    const sent: NonNullable<ActionTarget['responseFile']> = {
      contentTypes: ['image/png', 'image/jpeg'],
      maxBytes: 1_000_000,
      aiGenerated: true,
    };

    expect(defaultOutputName(target({ responseFile: sent }))).toBe('result.png');
    expect(defaultOutputName(target({ responseFile: null }))).toBe('result.json');
  });

  it('keeps result.json for a plain operation', () => {
    expect(defaultOutputName(target({}))).toBe('result.json');
  });
});

describe('withBranchDependency', () => {
  const check = buildStep({ id: 1, kind: 'action', kindConfig: { target: 'condition' } });
  const later = buildStep({ id: 2, position: 2 });

  it('adds the dependency and the branch edge, and the edge goes with its dependency', () => {
    const wired = withBranchDependency([check, later], 2, 1, 'then') as Step[];
    expect(wired[1].dependsOnStepIds).toEqual([1]);
    expect(wired[1].branchDependencies).toEqual({ '1': 'then' });
    expect(withBranchDependency(wired, 2, 1, 'else')?.[1].branchDependencies).toEqual({ '1': 'else' });
    expect(withoutBranchDependency(wired, 2, 1)[1]).toMatchObject({ dependsOnStepIds: [], branchDependencies: null });
  });

  it('turns an ordinary dependency into a branch one', () => {
    const plain = buildStep({ id: 2, position: 2, dependsOnStepIds: [1] });
    const wired = withBranchDependency([check, plain], 2, 1, 'else') as Step[];
    expect(wired[1].dependsOnStepIds).toEqual([1]);
    expect(wired[1].branchDependencies).toEqual({ '1': 'else' });
  });

  it('refuses a source that is not a condition and a loop', () => {
    expect(withBranchDependency([later, buildStep({ id: 3, position: 3 })], 3, 2, 'then')).toBeNull();
    const loop = buildStep({ ...check, dependsOnStepIds: [2] });
    expect(withBranchDependency([loop, later], 2, 1, 'then')).toBeNull();
  });

  it('drops the branch edges whose dependency a field edit removed', () => {
    const edges = { '1': 'then', '2': 'else' } as Step['branchDependencies'];
    expect(pruneBranches(edges, [2])).toEqual({ '2': 'else' });
    expect(pruneBranches(edges, [])).toBeNull();
  });
});

describe('withoutOrphanBranches', () => {
  const check = buildStep({ id: 1, kind: 'action', kindConfig: { target: 'condition' } });
  const post = buildStep({
    id: 3,
    position: 3,
    dependsOnStepIds: [1, 2],
    branchDependencies: { '1': 'then', '2': 'else' },
  });
  const other = buildStep({ id: 2, position: 2, kind: 'action', kindConfig: { target: 'condition' } });

  it('keeps the edges of Conditions and the step identity when nothing changes', () => {
    const steps = [check, other, post];
    expect(withoutOrphanBranches(steps)[2]).toBe(post);
  });

  it('drops the edges from a step that stopped being a Condition and keeps its dependency', () => {
    const plain = buildStep({ id: 2, position: 2 });
    expect(withoutOrphanBranches([check, plain, post])[2]).toMatchObject({
      dependsOnStepIds: [1, 2],
      branchDependencies: { '1': 'then' },
    });
    const all = withoutOrphanBranches([buildStep({ id: 1 }), plain, post]);
    expect(all[2].branchDependencies).toBeNull();
  });

  it('turns a Condition into another kind without leaving edges behind', () => {
    const steps = [withKind(check, 'wait'), other, post];
    expect(withoutOrphanBranches(steps)[2].branchDependencies).toEqual({ '2': 'else' });
  });
});

describe('withStepField', () => {
  it('updates one step field and prunes branches as updateStepField did', () => {
    const check = buildStep({ id: 1, kind: 'action', kindConfig: { target: 'condition' } });
    const other = buildStep({ id: 2, position: 2, kind: 'action', kindConfig: { target: 'condition' } });
    const post = buildStep({
      id: 3,
      position: 3,
      dependsOnStepIds: [1, 2],
      branchDependencies: { '1': 'then', '2': 'else' },
    });
    const steps = [check, other, post];

    const renamed = withStepField(steps, 3, 'name', 'Publish');
    expect(renamed[2]).toMatchObject({ name: 'Publish', branchDependencies: { '1': 'then', '2': 'else' } });
    expect(renamed[0]).toBe(check);

    expect(withStepField(steps, 3, 'dependsOnStepIds', [2])[2]).toMatchObject({
      dependsOnStepIds: [2],
      branchDependencies: { '2': 'else' },
    });

    const unconditioned = withStepField(steps, 2, 'kindConfig', { target: 'transform' });
    expect(unconditioned[1].kindConfig).toEqual({ target: 'transform' });
    expect(unconditioned[2].branchDependencies).toEqual({ '1': 'then' });
  });
});

describe('withTransformFormat', () => {
  const spec = (name: string) => [{ name, assetType: 'file', required: true, namePattern: null }];

  it('renames a default or empty output name to the new format and derives its specs', () => {
    expect(withTransformFormat({ outputFormat: 'json', outputName: 'result.json' }, 'text')).toEqual({
      kindConfig: { outputFormat: 'text', outputName: 'result.txt' },
      outputAssetSpecs: spec('result.txt'),
    });
    expect(withTransformFormat({ outputFormat: 'text' }, 'json')).toEqual({
      kindConfig: { outputFormat: 'json', outputName: 'result.json' },
      outputAssetSpecs: spec('result.json'),
    });
  });

  it('keeps a custom name, and the same format keeps the name it has', () => {
    expect(withTransformFormat({ outputFormat: 'json', outputName: 'totals.json' }, 'text')).toEqual({
      kindConfig: { outputFormat: 'text', outputName: 'totals.json' },
      outputAssetSpecs: spec('totals.json'),
    });
    expect(withTransformFormat({ outputFormat: 'json', outputName: 'result.json' }, 'json').kindConfig).toEqual({
      outputFormat: 'json',
      outputName: 'result.json',
    });
  });
});

describe('withBranchChoice', () => {
  it('sets, switches and clears one condition and leaves the others', () => {
    expect(withBranchChoice(null, 1, 'then')).toEqual({ '1': 'then' });
    expect(withBranchChoice({ '1': 'then', '2': 'else' }, 1, 'else')).toEqual({ '2': 'else', '1': 'else' });
    expect(withBranchChoice({ '1': 'then', '2': 'else' }, 1, null)).toEqual({ '2': 'else' });
    expect(withBranchChoice({ '1': 'then' }, 1, null)).toBeNull();
  });
});

describe('a Run a workflow step in the draft', () => {
  const kindConfig = {
    workflowId: 7,
    inputs: { client_name: { output: { step: 3, file: 'client.txt' } } },
    collect: [{ stepKey: '12', outputName: 'report.md' }],
    budgetCents: 300,
    outputName: 'reports',
  };

  it('sends its settings as they are, with no step cap of its own', () => {
    const payload = aggregatePayload(workflow, [
      buildStep({ id: 1, kind: 'run_workflow', kindConfig, budgetCents: 150, derivedEffect: 'send' }),
    ]);
    expect(payload.steps[0]).toMatchObject({ kind: 'run_workflow', kindConfig, budgetCents: null });
  });

  it('sends the For each settings as they are, the list naming a draft step by its key', () => {
    const forEach = {
      items: { output: { step: 'new-3', file: 'list.json' } },
      itemKey: 'id',
      maxItems: 40,
      maxParallel: 2,
      onItemFailure: 'fail_fast' as const,
    };
    const payload = aggregatePayload(workflow, [
      buildStep({ id: 1, kind: 'run_workflow', kindConfig: { workflowId: 7, forEach } }),
    ]);
    expect(payload.steps[0].kindConfig).toEqual({ workflowId: 7, forEach });
  });

  it('runs no session, so a new one takes no agent and a changed one is cleared', () => {
    const fresh = draftStep([], '', 'run_workflow');
    expect(fresh).toMatchObject({
      kind: 'run_workflow',
      name: 'Run a workflow 1',
      allowNonInteractive: true,
      derivedEffect: null,
    });
    const changed = withKind(buildStep({ id: 2, agentId: 4, preferredModel: 'x' }), 'run_workflow');
    expect(changed).toMatchObject({
      kind: 'run_workflow',
      agentId: null,
      preferredModel: null,
      allowNonInteractive: true,
    });
  });
});

describe('For each defaults', () => {
  it('is a Run a workflow step with the loop limits and the list it hands on', () => {
    const step = newForEachStep([]);

    expect(step).toMatchObject({ kind: 'run_workflow', name: 'For each item', allowNonInteractive: true });
    expect(step.kindConfig).toEqual({
      inputs: {},
      collect: [],
      outputName: 'run',
      forEach: { items: {}, maxItems: 25, maxParallel: 3, onItemFailure: 'continue' },
    });
    expect(step.outputAssetSpecs.map((spec) => spec.name)).toEqual(['run/items.json']);
    expect(isForEach(step)).toBe(true);
    expect(isForEach(draftStep([], '', 'run_workflow'))).toBe(false);
  });
});

describe('Run a workflow defaults', () => {
  it('starts with no workflow, no inputs and the run output folder', () => {
    expect(draftStep([], '', 'run_workflow').kindConfig).toEqual({ inputs: {}, collect: [], outputName: 'run' });
    expect(withKind(buildStep({ id: 2 }), 'run_workflow').kindConfig).toEqual({
      inputs: {},
      collect: [],
      outputName: 'run',
    });
  });

  it('names the files it hands on under its output folder', () => {
    const collect = [
      { stepKey: '12', outputName: 'report.md' },
      { stepKey: '13', outputName: 'data.json' },
    ];
    expect(runWorkflowOutputSpecs({ collect, outputName: 'reports' }).map((spec) => spec.name)).toEqual([
      'reports/report.md',
      'reports/data.json',
    ]);
    expect(runWorkflowOutputSpecs({ collect }).map((spec) => spec.name)).toEqual(['run/report.md', 'run/data.json']);
    expect(runWorkflowOutputSpecs({})).toEqual([]);
  });

  it('names the item list and one list per collected output for a For each', () => {
    const collect = [
      { stepKey: '12', outputName: 'report.md' },
      { stepKey: '13', outputName: 'data' },
    ];
    const forEach = { items: { context: 'input.list' } };
    expect(runWorkflowOutputSpecs({ collect, outputName: 'reports', forEach }).map((spec) => spec.name)).toEqual([
      'reports/items.json',
      'reports/report.md.json',
      'reports/data.json',
    ]);
    expect(runWorkflowOutputSpecs({ forEach }).map((spec) => spec.name)).toEqual(['run/items.json']);
  });
});
