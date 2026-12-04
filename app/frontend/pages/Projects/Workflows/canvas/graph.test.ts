import { describe, expect, it } from 'vitest';

import type { ModuleBlock, Step } from '@/types/generated';
import { buildCompositeBlock } from 'test/factories/moduleBlock';
import { buildRunnableWorkflow } from 'test/factories/runnableWorkflow';

import { draftBlockStep, draftDataStep, draftStep } from '../builderDraft';
import type { WorkflowIssue } from '../dataFlow';

import { edgesSignature, toCanvasGraph } from './graph';

const block = (key: string, ports: ModuleBlock['ports']): ModuleBlock => ({
  key,
  label: key,
  executor: 'action',
  config: {},
  origin: 'web',
  reviewState: 'reviewed',
  status: 'valid',
  reason: null,
  unresolved: false,
  effect: 'read',
  description: null,
  composite: null,
  source: 'project',
  version: 1,
  fromPackage: null,
  available: true,
  unavailableReason: null,
  outputFile: null,
  ports,
  target: {
    type: 'wrapper',
    connection: null,
    operation: 'x',
    name: 'x',
    mcpServerId: null,
    tool: null,
    toolId: 1,
    apiOperationId: null,
  },
});

const fetchBlock = block('fetch', { in: {}, out: { rows: 'list<row>' } });
const sendBlock = block('send', { in: { row: 'row', note: 'string' }, out: {} });

const withId = (step: Step, id: number, patch: Partial<Step> = {}): Step => ({ ...step, id, position: id, ...patch });
const agent = (id: number, deps: number[] = []) => withId(draftStep([], `Agent ${id}`), id, { dependsOnStepIds: deps });
const input = (steps: Step[], extra: Partial<Parameters<typeof toCanvasGraph>[0]> = {}) => ({
  steps,
  issues: [],
  blocks: [fetchBlock, sendBlock],
  selectedId: null,
  readOnly: false,
  ...extra,
});

const issue = (patch: Partial<WorkflowIssue>): WorkflowIssue => ({
  severity: 'error',
  code: 'type_mismatch',
  stepKey: '2',
  field: 'arguments.row',
  message: 'bad',
  ...patch,
});

describe('toCanvasGraph', () => {
  it('draws a branch edge only from a Condition', () => {
    const steps = [agent(1), { ...agent(2, [1]), branchDependencies: { '1': 'then' } as Step['branchDependencies'] }];
    const { edges } = toCanvasGraph(input(steps));

    expect(edges.find((e) => e.id === 'dep:1->2')).toMatchObject({ sourceHandle: 'out' });
    expect(edges.find((e) => e.id === 'dep:1->2')?.data).toBeUndefined();
  });

  it('draws a branch edge from the condition handle with its label', () => {
    const condition = withId(draftDataStep([], 'condition'), 1);
    const steps = [
      condition,
      agent(2, [1]),
      { ...agent(3, [1]), branchDependencies: { '1': 'else' } as Step['branchDependencies'] },
      { ...agent(4, [1]), branchDependencies: { '1': 'then' } as Step['branchDependencies'] },
    ];
    const { edges, nodes } = toCanvasGraph(input(steps));

    const byId = new Map(edges.map((e) => [e.id, e]));
    expect(byId.get('dep:1->2')?.sourceHandle).toBe('out');
    expect(byId.get('dep:1->3')).toMatchObject({ sourceHandle: 'branch:else', data: { branch: 'else' } });
    expect(byId.get('dep:1->4')).toMatchObject({ sourceHandle: 'branch:then', data: { branch: 'then' } });
    expect(byId.get('dep:1->3')?.className).not.toBe(byId.get('dep:1->4')?.className);
    expect(nodes[0].ariaLabel).toContain('Condition Condition');
  });

  it('names the workflow a Run a workflow node runs and draws its collected outputs as out ports', () => {
    const run = withId(draftStep([], 'Build the report', 'run_workflow'), 1, {
      kindConfig: { workflowId: 7, collect: [{ stepKey: '12', outputName: 'report.md' }] },
    });
    const plain = withId(draftStep([], 'Empty', 'run_workflow'), 2, { kindConfig: { workflowId: 8 } });
    const { nodes } = toCanvasGraph(input([run, plain], { runnableWorkflows: [buildRunnableWorkflow({ id: 7 })] }));

    expect(nodes[0].data).toMatchObject({
      kindLabel: 'Run a workflow',
      blockLabel: 'Client report',
      ports: { in: [], out: [{ name: 'report.md', type: 'aixle/string@1', invalid: false }] },
    });
    expect(nodes[1].data).toMatchObject({ blockLabel: null, ports: null });
  });

  it("types the collected outputs with what the body declares and shows the body's current effect", () => {
    const run = withId(draftStep([], 'Build the report', 'run_workflow'), 1, {
      kindConfig: {
        workflowId: 7,
        collect: [
          { stepKey: '12', outputName: 'report.md' },
          { stepKey: '99', outputName: 'gone.md' },
        ],
      },
      derivedEffect: 'send',
    });
    const body = buildRunnableWorkflow({ id: 7, effect: 'read' });
    const { nodes } = toCanvasGraph(input([run], { runnableWorkflows: [body] }));

    expect(nodes[0].data.ports?.out).toEqual([
      { name: 'report.md', type: 'aixle/string@1', invalid: false },
      { name: 'gone.md', type: null, invalid: false },
    ]);
    expect(nodes[0].data.bodyEffect).toBe('read');
    expect(
      toCanvasGraph(input([run], { runnableWorkflows: [{ ...body, effect: 'write' }] })).nodes[0].data.bodyEffect,
    ).toBe('write');
    expect(toCanvasGraph(input([run])).nodes[0].data.bodyEffect).toBe('send');
  });

  it('makes one node per step of every kind', () => {
    const steps = (['agent', 'approval', 'wait', 'action'] as const).map((kind, i) =>
      withId(draftStep([], `S${i}`, kind), i + 1),
    );
    const { nodes } = toCanvasGraph(input(steps));
    expect(nodes.map((n) => n.data.kindLabel)).toEqual(['Session', 'Approval', 'Wait', 'Action']);
    expect(nodes.every((n) => n.type === 'step')).toBe(true);
  });

  it('names each node for assistive tech with its dependencies and problem count', () => {
    const steps = [agent(1), agent(2, [1])];
    const { nodes } = toCanvasGraph(
      input(steps, { issues: [issue({ code: 'x', stepKey: '2', field: 'instructions' })] }),
    );
    expect(nodes[1].ariaLabel).toBe('Session Agent 2, runs after Agent 1, 1 problem');
    expect(nodes[0].ariaLabel).toBe('Session Agent 1, 0 problems');
  });

  it('draws one dependency edge per dependency and skips missing ones', () => {
    const { edges } = toCanvasGraph(input([agent(1), agent(2, [1, 99])]));
    expect(edges).toEqual([{ id: 'dep:1->2', source: '1', target: '2', sourceHandle: 'out', targetHandle: 'in' }]);
  });

  it('marks selection and locks nodes when read-only', () => {
    const { nodes } = toCanvasGraph(input([agent(1)], { selectedId: 1, readOnly: true }));
    expect(nodes[0]).toMatchObject({ selected: true, draggable: false, connectable: false, deletable: false });
  });

  describe('block ports', () => {
    const producer = withId(draftBlockStep([], fetchBlock), 1);
    const consumer = withId(draftBlockStep([], sendBlock), 2, {
      dependsOnStepIds: [1],
      kindConfig: {
        ...draftBlockStep([], sendBlock).kindConfig,
        arguments: { row: '{{output:1:rows.json}}', note: 'plain' },
      },
    });

    it('lists the ports of a loaded block and none otherwise', () => {
      const { nodes } = toCanvasGraph(input([producer, agent(3)]));
      expect(nodes[0].data.ports).toEqual({ in: [], out: [{ name: 'rows', type: 'list<row>', invalid: false }] });
      expect(nodes[1].data.ports).toBeNull();
      expect(toCanvasGraph(input([producer], { blocks: [] })).nodes[0].data.ports).toBeNull();
    });

    it('replaces the dependency edge of the same pair with a data edge', () => {
      const { edges } = toCanvasGraph(input([producer, consumer]));
      expect(edges).toEqual([
        {
          id: 'data:1.rows->2.row',
          source: '1',
          target: '2',
          sourceHandle: 'out:rows',
          targetHandle: 'in:row',
          data: { invalid: false, family: 'any' },
        },
      ]);
    });

    it('does not treat a reference inside longer text as a binding', () => {
      const mixed = withId(consumer, 2, {
        kindConfig: { ...consumer.kindConfig, arguments: { row: 'see {{output:1:rows.json}}' } },
      });
      expect(toCanvasGraph(input([producer, mixed])).edges.map((e) => e.id)).toEqual(['dep:1->2']);
    });

    it('reports which in ports are bound and whether the step can be bound at all', () => {
      const { nodes } = toCanvasGraph(input([producer, consumer]));
      expect(nodes[1].data.binding?.bound).toEqual(['row']);
      const mcp = withId(consumer, 2, { kindConfig: { ...consumer.kindConfig, target: 'mcp_tool' } });
      expect(toCanvasGraph(input([producer, mcp])).nodes[1].data.binding?.bindable).toBe(true);
      const wrapper = withId(consumer, 2, { kindConfig: { ...consumer.kindConfig, target: 'wrapper' } });
      expect(toCanvasGraph(input([producer, wrapper])).nodes[1].data.binding?.bindable).toBe(false);
    });

    it('colours a data edge by its source port and leaves dependency edges neutral', () => {
      const lookup = withId(draftBlockStep([], block('lookup', { in: {}, out: { customer: 'aixle/record@1' } })), 1);
      const reader = withId(draftBlockStep([], sendBlock), 2, {
        dependsOnStepIds: [1],
        kindConfig: { ...consumer.kindConfig, arguments: { row: '{{output:1:customer.json}}' } },
      });
      const blocks = [block('lookup', { in: {}, out: { customer: 'aixle/record@1' } }), sendBlock];
      const { edges } = toCanvasGraph(input([lookup, reader, agent(3, [2])], { blocks }));

      const byId = new Map(edges.map((e) => [e.id, e]));
      expect(byId.get('data:1.customer->2.row')?.data).toEqual({ invalid: false, family: 'record' });
      expect(byId.get('dep:2->3')?.data?.family).toBeUndefined();
    });

    it('marks the edge and the chip of a type mismatch', () => {
      const { nodes, edges } = toCanvasGraph(input([producer, consumer], { issues: [issue({})] }));
      expect(edges[0].data).toEqual({ invalid: true, family: 'any' });
      expect(nodes[1].data.ports?.in).toEqual([
        { name: 'row', type: 'row', invalid: true },
        { name: 'note', type: 'string', invalid: false },
      ]);
    });
  });

  it('keeps the data object of an unchanged step across calls and replaces it when its problems change', () => {
    const steps = [agent(1), agent(2)];
    const first = toCanvasGraph(input(steps)).nodes;
    const again = toCanvasGraph(input(steps, { selectedId: 2 })).nodes;
    expect(again[0].data).toBe(first[0].data);
    expect(again[1].data).toBe(first[1].data);
    const withProblem = toCanvasGraph(input(steps, { issues: [issue({ stepKey: '1', field: 'instructions' })] })).nodes;
    expect(withProblem[0].data).not.toBe(first[0].data);
    expect(withProblem[1].data).toBe(first[1].data);
  });

  it('lets a stored position win over the auto-layout', () => {
    const stored = { ...agent(1), canvasPosition: { x: 12, y: 34 } };
    const { nodes } = toCanvasGraph(input([stored, agent(2)]));
    expect(nodes[0].position).toEqual({ x: 12, y: 34 });
    expect(nodes[1].position.x).toBeGreaterThan(12);
  });
});

describe('toCanvasGraph with composite blocks', () => {
  const INSTANCE = '11111111-1111-4111-8111-111111111111';
  const member = (id: number, node: string, deps: number[] = [], patch: Partial<Step> = {}) =>
    withId(draftStep([], `Inner ${id}`), id, {
      dependsOnStepIds: deps,
      composite: { ref: 'local/invoice-flow@1', instance: INSTANCE, node },
      ...patch,
    });
  const steps = [
    agent(1),
    member(2, 'summarise', [1], { budgetCents: 40 }),
    member(3, 'send_invoice', [2]),
    agent(4, [3]),
  ];
  const composites = (extra: Partial<Parameters<typeof toCanvasGraph>[0]> = {}) =>
    toCanvasGraph(input(steps, { blocks: [buildCompositeBlock()], ...extra }));

  it('collapses an instance to one node by default and draws the edges to it', () => {
    const { nodes, groups, edges } = composites();

    expect(nodes.map((n) => n.id)).toEqual(['1', '4']);
    expect(groups.map((n) => [n.id, n.data.expanded])).toEqual([[`group:${INSTANCE}`, false]]);
    expect(edges.map((e) => [e.source, e.target])).toEqual([
      ['1', `group:${INSTANCE}`],
      [`group:${INSTANCE}`, '4'],
    ]);
  });

  it('puts the node at the top-left of its steps', () => {
    const placed = steps.map((s) =>
      s.id === 2
        ? { ...s, canvasPosition: { x: 300, y: 40 } }
        : s.id === 3
          ? { ...s, canvasPosition: { x: 620, y: 10 } }
          : s,
    );

    const { groups } = toCanvasGraph(input(placed, { blocks: [buildCompositeBlock()] }));

    expect(groups[0].position).toEqual({ x: 300, y: 10 });
  });

  it('shows the steps and a frame behind them when the instance is expanded, and leaves the edges alone', () => {
    const { nodes, groups, edges } = composites({ expanded: new Set([INSTANCE]) });

    expect(nodes.map((n) => n.id)).toEqual(['1', '2', '3', '4']);
    expect(groups.map((n) => [n.id, n.data.expanded, n.zIndex])).toEqual([[`frame:${INSTANCE}`, true, -1]]);
    expect(edges.map((e) => e.id)).toEqual(['dep:1->2', 'dep:2->3', 'dep:3->4']);
  });

  it('gathers the problems of the inner steps on the node, each with its step', () => {
    const { groups } = composites({
      issues: [
        issue({ stepKey: '2', field: 'instructions' }),
        issue({ stepKey: '3', field: 'instructions' }),
        issue({ stepKey: '1' }),
      ],
    });

    expect(groups[0].data.problems.map((p) => [p.step.id, p.issues.length])).toEqual([
      [2, 1],
      [3, 1],
    ]);
    expect(groups[0].ariaLabel).toBe('Group Invoice flow, 2 steps, 2 problems, collapsed');
  });

  it('lists a problem about a shared binding once, whichever step of the instance reports it', () => {
    const { groups } = composites({
      issues: [
        issue({ stepKey: '2', field: 'bindings.invoice', code: 'type_mismatch' }),
        issue({ stepKey: '3', field: 'bindings.invoice', code: 'type_mismatch' }),
        issue({ stepKey: '3', field: 'bindings.other', code: 'type_mismatch' }),
        issue({ stepKey: '3', field: 'instructions' }),
      ],
    });

    expect(groups[0].data.problems.map((p) => [p.step.id, p.issues.map((i) => i.field)])).toEqual([
      [2, ['bindings.invoice']],
      [3, ['bindings.other', 'instructions']],
    ]);
    expect(groups[0].ariaLabel).toBe('Group Invoice flow, 2 steps, 3 problems, collapsed');
  });

  it('summarises the block: ports, the sum of the caps and a newer version', () => {
    const { groups } = composites({
      blocks: [buildCompositeBlock(), buildCompositeBlock({ key: 'local/invoice-flow@2' })],
    });

    expect(groups[0].data.summary).toMatchObject({ label: 'Invoice flow', capCents: 40, newerVersion: 2 });
  });

  it('makes a group draggable only when the canvas is editable', () => {
    expect(composites().groups[0].draggable).toBe(true);
    expect(composites({ readOnly: true }).groups[0].draggable).toBe(false);
  });
});

describe('toCanvasGraph with bound block ports', () => {
  const A = '11111111-1111-4111-8111-111111111111';
  const B = '22222222-2222-4222-8222-222222222222';
  const producerBlock = buildCompositeBlock(
    { key: 'local/producer@1', label: 'Producer', ports: { in: {}, out: { summary: 'string', goal: 'string' } } },
    {
      ports: {
        in: {},
        out: {
          summary: { type: 'aixle/string@1', step: 'work', output: 'summary.md' },
          goal: { type: 'string', step: 'work', output: 'goal.md' },
        },
      },
      steps: [{ key: 'work', name: 'Work', kind: 'agent' }],
    },
  );
  const consumerBlock = buildCompositeBlock(
    { key: 'local/consumer@1', label: 'Consumer', ports: { in: { notes: 'string', goal: 'string' }, out: {} } },
    {
      ports: {
        in: {
          notes: { type: 'string', description: null, targets: [], consumers: ['write'], wholeArgument: false },
          goal: { type: 'string', description: null, targets: [], consumers: ['write'], wholeArgument: false },
          fixed: { type: 'string', description: null, targets: [], consumers: ['write'], wholeArgument: false },
        },
        out: {},
      },
      steps: [
        { key: 'write', name: 'Write', kind: 'agent' },
        { key: 'review', name: 'Review', kind: 'agent' },
      ],
    },
  );
  const blocks = [producerBlock, consumerBlock];
  const instanceStep = (id: number, instance: string, ref: string, node: string, patch: Partial<Step> = {}) =>
    withId(draftStep([], `Inner ${id}`), id, { composite: { ref, instance, node }, ...patch });
  const upstream = (patch: Partial<Step> = {}) => instanceStep(2, A, producerBlock.key, 'work', patch);
  const downstream = (bindings: Step['portBindings'], patch: Partial<Step> = {}) =>
    instanceStep(3, B, consumerBlock.key, 'write', { portBindings: bindings, dependsOnStepIds: [2], ...patch });
  const bound = {
    notes: { output: { step: 2, file: 'summary.md' }, creates_dependency: true },
    goal: { output: { step: 2, file: 'goal.md' }, creates_dependency: true },
  };
  const graph = (steps: Step[], extra: Partial<Parameters<typeof toCanvasGraph>[0]> = {}) =>
    toCanvasGraph(input(steps, { blocks, ...extra }));

  it('draws one edge per bound port between two collapsed groups, and no merged edge between them', () => {
    const { edges } = graph([upstream({ portBindings: {} }), downstream(bound)]);

    expect(edges).toEqual([
      {
        id: `bind:${B}.notes`,
        source: `group:${A}`,
        target: `group:${B}`,
        sourceHandle: 'out:summary',
        targetHandle: 'in:notes',
        data: { invalid: false, family: 'text' },
      },
      {
        id: `bind:${B}.goal`,
        source: `group:${A}`,
        target: `group:${B}`,
        sourceHandle: 'out:goal',
        targetHandle: 'in:goal',
        data: { invalid: false, family: 'any' },
      },
    ]);
  });

  it('draws the edge to the frame of an expanded group, from the step that writes the file', () => {
    const { edges } = graph([upstream({ portBindings: {} }), downstream(bound)], { expanded: new Set([A, B]) });

    expect(edges.map((e) => [e.id, e.source, e.target, e.sourceHandle, e.targetHandle])).toEqual([
      [`bind:${B}.notes`, '2', `frame:${B}`, 'out', 'in:notes'],
      [`bind:${B}.goal`, '2', `frame:${B}`, 'out', 'in:goal'],
    ]);
  });

  it('keeps a dependency that no binding explains', () => {
    const other = withId(draftStep([], 'Other'), 1);
    const { edges } = graph([other, upstream({ portBindings: {} }), downstream(bound, { dependsOnStepIds: [1, 2] })]);

    expect(edges.map((e) => e.id)).toEqual([`grp:1->group:${B}`, `bind:${B}.notes`, `bind:${B}.goal`]);
  });

  it('marks a bound port edge invalid from a bindings type_mismatch', () => {
    const { edges } = graph([upstream({ portBindings: {} }), downstream(bound)], {
      issues: [issue({ stepKey: '3', field: 'bindings.goal' })],
    });

    expect(edges.map((e) => [e.id, (e.data as { invalid: boolean }).invalid])).toEqual([
      [`bind:${B}.notes`, false],
      [`bind:${B}.goal`, true],
    ]);
  });

  it('draws no edge for a literal, and one from the start node for a context value once that node exists', () => {
    const steps = [
      upstream({ portBindings: {} }),
      downstream({ notes: { literal: 'hello' }, goal: { context: 'period.week_start' } }, { dependsOnStepIds: [] }),
    ];

    expect(graph(steps).edges).toEqual([]);
    expect(
      graph(steps, {
        startOutputs: [{ key: 'period.week_start', type: null, label: 'Start of this week', triggers: ['schedule'] }],
      }).edges,
    ).toEqual([
      {
        id: `bind:${B}.goal`,
        source: 'start',
        target: `group:${B}`,
        sourceHandle: 'out:ctx:period.week_start',
        targetHandle: 'in:goal',
        data: { invalid: false, family: 'any' },
      },
    ]);
  });

  it('keeps an approval that gates the instance for another reason, and a producer edge to another step', () => {
    const approval = withId(draftStep([], 'Approve', 'approval'), 5, { dependsOnStepIds: [2] });
    const review = instanceStep(4, B, consumerBlock.key, 'review', { portBindings: bound, dependsOnStepIds: [2] });
    const { edges } = graph([
      upstream({ portBindings: {} }),
      approval,
      downstream(bound, { dependsOnStepIds: [2, 5] }),
      review,
    ]);

    expect(edges.map((e) => e.id)).toEqual([
      `grp:group:${A}->5`,
      `grp:5->group:${B}`,
      `grp:group:${A}->group:${B}`,
      `bind:${B}.notes`,
      `bind:${B}.goal`,
    ]);
  });

  it('keeps the dependency edge when the binding did not create the dependency', () => {
    const loose = { notes: { output: { step: 2, file: 'summary.md' }, creates_dependency: false } };
    const { edges } = graph([upstream({ portBindings: {} }), downstream(loose)]);

    expect(edges.map((e) => e.id)).toEqual([`grp:group:${A}->group:${B}`, `bind:${B}.notes`]);
  });

  it('draws nothing for a producer that is not in the workflow, and reads a draft key', () => {
    const missing = { notes: { output: { step: 99, file: 'x.md' }, creates_dependency: true } };
    expect(graph([downstream(missing, { dependsOnStepIds: [] })]).edges).toEqual([]);

    const draft = withId(draftStep([], 'Draft'), -2);
    const viaDraft = { notes: { output: { step: 'new-2', file: 'x.md' }, creates_dependency: false } };
    const { edges } = graph([draft, downstream(viaDraft, { dependsOnStepIds: [] })]);
    expect(edges.map((e) => [e.id, e.source, e.sourceHandle])).toEqual([[`bind:${B}.notes`, '-2', 'out']]);
  });

  it('changes the edge signature when a binding moves to another out port of the same producer', () => {
    const edge = { id: `bind:${B}.notes`, source: `group:${A}`, target: `group:${B}`, targetHandle: 'in:notes' };
    const before = edgesSignature([{ ...edge, sourceHandle: 'out:summary' }]);

    expect(edgesSignature([{ ...edge, sourceHandle: 'out:goal' }])).not.toBe(before);
    expect(edgesSignature([{ ...edge, sourceHandle: 'out:summary' }])).toBe(before);
  });

  it('changes the edge signature when the family of the port it leaves changes', () => {
    const edge = { id: `bind:${B}.notes`, source: `group:${A}`, target: `group:${B}`, sourceHandle: 'out:summary' };
    const before = edgesSignature([{ ...edge, data: { family: 'text' } }]);

    expect(edgesSignature([{ ...edge, data: { family: 'record' } }])).not.toBe(before);
    expect(edgesSignature([{ ...edge, data: { family: 'text' } }])).toBe(before);
  });

  it('draws no per-port edge for a legacy instance and keeps the merged one', () => {
    const { edges } = graph([upstream(), downstream(null)]);

    expect(edges.map((e) => e.id)).toEqual([`grp:group:${A}->group:${B}`]);
  });
});

describe('toCanvasGraph start node', () => {
  const A = '11111111-1111-4111-8111-111111111111';
  const outputs = [
    { key: 'fired_at', type: 'aixle/datetime@1', label: 'When the schedule fired', triggers: ['schedule'] },
    { key: 'webhook.payload', type: 'aixle/record@1', label: 'The request body', triggers: ['webhook'] },
  ];

  it('draws the start node left of the steps with one handle per output', () => {
    const steps = [agent(1), agent(2, [1])];
    const { nodes, start } = toCanvasGraph(input(steps, { startOutputs: outputs }));
    const left = Math.min(...nodes.map((n) => n.position.x));
    const top = Math.min(...nodes.map((n) => n.position.y));

    expect(start).toMatchObject({
      id: 'start',
      type: 'start',
      draggable: false,
      deletable: false,
      selectable: true,
      position: { x: left - 240 - 120, y: top },
    });
    expect(toCanvasGraph(input(steps, { startOutputs: outputs, readOnly: true })).start?.selectable).toBe(false);
    expect(start?.data.outputs.map((o) => o.handle)).toEqual(['out:ctx:fired_at', 'out:ctx:webhook.payload']);
    expect(start?.data.outputs[0].label).toBe('When the schedule fired (aixle/datetime@1), from schedule');
    expect(start?.ariaLabel).toBe(
      'Start, outputs: When the schedule fired (aixle/datetime@1), from schedule; The request body (aixle/record@1), from webhook',
    );
  });

  it('draws no start node without a list of outputs, and a start node with a hint when the list is empty', () => {
    const steps = [agent(1)];

    expect(toCanvasGraph(input(steps)).start).toBeNull();
    const empty = toCanvasGraph(input(steps, { startOutputs: [] })).start;
    expect(empty?.data.outputs).toEqual([]);
    expect(empty?.ariaLabel).toBe('Start, no outputs yet');
  });

  it('draws the edge of a context binding from the start node, invalid when no output provides the key', () => {
    const steps = [
      withId(draftBlockStep([], fetchBlock), 1),
      ...[2, 3].map((id, i) =>
        withId(draftStep([], `M${i}`), id, {
          composite: { ref: buildCompositeBlock().key, instance: A, node: i === 0 ? 'summarise' : 'send_invoice' },
          portBindings: { invoice: { context: 'fired_at' } },
        }),
      ),
    ];
    const edges = (list: typeof outputs) =>
      toCanvasGraph(input(steps, { blocks: [fetchBlock, buildCompositeBlock()], startOutputs: list })).edges;

    expect(edges(outputs).map((e) => [e.id, e.source, e.sourceHandle])).toEqual([
      [`bind:${A}.invoice`, 'start', 'out:ctx:fired_at'],
    ]);
    expect(edges(outputs)[0].data).toEqual({ invalid: false, family: 'time' });
    expect(edges([]).map((e) => e.data)).toEqual([{ invalid: true, missing: true, family: 'any' }]);
  });

  const bound = (context: string) => [
    withId(draftBlockStep([], fetchBlock), 1),
    ...[2, 3].map((id, i) =>
      withId(draftStep([], `M${i}`), id, {
        composite: { ref: buildCompositeBlock().key, instance: A, node: i === 0 ? 'summarise' : 'send_invoice' },
        portBindings: { invoice: { context } },
      }),
    ),
  ];
  const graphOf = (context: string, list: typeof outputs | undefined, extra = {}) =>
    toCanvasGraph(input(bound(context), { blocks: [fetchBlock, buildCompositeBlock()], startOutputs: list, ...extra }));

  it('draws a sub-path of a record output from that output handle', () => {
    const { edges } = graphOf('webhook.payload.customer.id', outputs);

    expect(edges.map((e) => [e.source, e.sourceHandle, (e.data as { invalid: boolean }).invalid])).toEqual([
      ['start', 'out:ctx:webhook.payload', false],
    ]);
    expect(edges[0].data).toMatchObject({ family: 'record' });
  });

  it('shows a stored key that no output provides as an invalid row and edge on the start node', () => {
    const { edges, start } = graphOf('period.week_start', outputs);

    expect(start?.data.outputs.at(-1)).toMatchObject({
      key: 'period.week_start',
      missing: true,
      handle: 'out:ctx:period.week_start',
      label: 'period.week_start, not provided by any trigger',
    });
    expect(edges[0]).toMatchObject({
      sourceHandle: 'out:ctx:period.week_start',
      data: { invalid: true, missing: true },
    });
    expect(start?.ariaLabel).toContain('period.week_start, not provided by any trigger');
  });

  it('draws no context edge or missing row while the outputs could not be loaded', () => {
    const { edges, start } = graphOf('period.week_start', undefined, { startError: true });

    expect(edges).toEqual([]);
    expect(start?.data).toMatchObject({ outputs: [], error: true });
    expect(start?.ariaLabel).toBe('Start, the trigger outputs could not be loaded');
  });

  it("follows a block step's connection when the nodes change under the same step", () => {
    const step = withId(draftBlockStep([], fetchBlock), 1);
    const contract = (connectPath: string | null) => [
      {
        id: 'block:fetch',
        name: 'fetch',
        category: 'Apps' as const,
        origin: 'project' as const,
        inPorts: {},
        outPorts: {},
        settings: {},
        effect: 'read' as const,
        connection: { connectorId: 5, connectorName: 'CRM', state: 'needs_connection' as const, connectPath },
      },
    ];

    const before = toCanvasGraph(input([step], { contractNodes: contract(null) })).nodes[0].data.connection;
    const after = toCanvasGraph(input([step], { contractNodes: contract('/oauth/api_connectors/5/connect') })).nodes[0]
      .data.connection;

    expect(before?.connectPath).toBeNull();
    expect(after?.connectPath).toBe('/oauth/api_connectors/5/connect');
    expect(toCanvasGraph(input([step])).nodes[0].data.connection).toBeNull();
  });
});
