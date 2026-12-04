import { describe, expect, it } from 'vitest';

import type { Step } from '@/types/generated';

import {
  allowedEffects,
  describeFileLink,
  fieldsFor,
  fileSources,
  fromArguments,
  fromLinkArgument,
  MAX_OUTPUT_TOKENS,
  toArguments,
  toLinkArgument,
  withArgumentLiteral,
  withoutPortBinding,
  withPortBinding,
} from './actionArguments';
import { aggregatePayload, draftStep } from './builderDraft';

const schema = {
  type: 'object',
  required: ['title'],
  properties: {
    title: { type: 'string', description: 'Issue title' },
    points: { type: 'integer' },
    ratio: { type: 'number' },
    draft: { type: 'boolean' },
    priority: { type: 'string', enum: ['low', 'high'] },
    labels: { type: 'array', items: { type: 'string' } },
    meta: { type: 'object' },
    anything: {},
  },
};

describe('fieldsFor', () => {
  it('maps each top-level property to a field', () => {
    expect(fieldsFor(schema).map(({ name, type, required }) => ({ name, type, required }))).toEqual([
      { name: 'title', type: 'string', required: true },
      { name: 'points', type: 'integer', required: false },
      { name: 'ratio', type: 'number', required: false },
      { name: 'draft', type: 'boolean', required: false },
      { name: 'priority', type: 'enum', required: false },
      { name: 'labels', type: 'json', required: false },
      { name: 'meta', type: 'json', required: false },
      { name: 'anything', type: 'json', required: false },
    ]);
  });

  it('keeps the enum options and the description', () => {
    const fields = fieldsFor(schema);
    expect(fields.find((f) => f.name === 'priority')?.options).toEqual(['low', 'high']);
    expect(fields.find((f) => f.name === 'title')?.description).toBe('Issue title');
  });

  it('is empty for a schema without properties', () => {
    expect(fieldsFor({})).toEqual([]);
  });
});

describe('toArguments', () => {
  const fields = fieldsFor(schema);

  it('converts each value to its field type and leaves empty values out', () => {
    expect(
      toArguments(
        { title: 'Bug', points: '3', ratio: '0.5', draft: 'true', priority: 'high', labels: '["a","b"]', meta: '' },
        fields,
      ),
    ).toEqual({ title: 'Bug', points: 3, ratio: 0.5, draft: true, priority: 'high', labels: ['a', 'b'] });
  });

  it('keeps a context placeholder as a string in any field', () => {
    const values = {
      title: '{{context:issue.title}}',
      points: '{{context:issue.points}}',
      draft: '{{context:issue.draft}}',
      labels: '{{context:issue.labels}}',
    };
    expect(toArguments(values, fields)).toEqual(values);
  });

  it('keeps text that is not a valid number or JSON as typed', () => {
    expect(toArguments({ points: 'abc', labels: '[1,' }, fields)).toEqual({ points: 'abc', labels: '[1,' });
  });

  it('keeps a placeholder inside a text value', () => {
    expect(toArguments({ title: 'Fix {{context:issue.key}} now' }, fields)).toEqual({
      title: 'Fix {{context:issue.key}} now',
    });
  });
});

describe('fromArguments', () => {
  const fields = fieldsFor(schema);

  it('round trips typed values and placeholders', () => {
    const values = {
      title: 'Bug',
      points: '3',
      ratio: '0.5',
      draft: 'false',
      priority: 'low',
      labels: '{{context:issue.labels}}',
      meta: '{\n  "a": 1\n}',
    };
    expect(fromArguments(toArguments(values, fields), fields)).toEqual(values);
  });

  it('is empty for missing arguments', () => {
    expect(fromArguments({}, fields)).toEqual({});
  });
});

describe('allowedEffects', () => {
  it('never lists an effect below the base', () => {
    expect(allowedEffects('read')).toEqual(['read', 'write', 'send', 'irreversible']);
    expect(allowedEffects('write')).toEqual(['write', 'send', 'irreversible']);
    expect(allowedEffects('irreversible')).toEqual(['irreversible']);
  });
});

const action = (id: number, patch: Partial<Step['kindConfig']> = {}, deps: number[] = []): Step => ({
  ...draftStep([], `Step ${id}`, 'action'),
  id,
  position: id,
  dependsOnStepIds: deps,
  kindConfig: { target: 'mcp_tool', arguments: {}, ...patch },
});

describe('withPortBinding', () => {
  const bind = { from: 1, port: 'rows', to: 2, argument: 'input' };

  it('writes the whole-value output token and the dependency it needs', () => {
    const next = withPortBinding([action(1), action(2)], bind);
    const target = next?.find((s) => s.id === 2);
    expect(target?.kindConfig.arguments).toEqual({ input: '{{output:1:rows.json}}' });
    expect(target?.dependsOnStepIds).toEqual([1]);
  });

  it('keeps an existing dependency and the other arguments', () => {
    const next = withPortBinding([action(1), action(2, { arguments: { other: 'x' } }, [1])], bind);
    const target = next?.find((s) => s.id === 2);
    expect(target?.dependsOnStepIds).toEqual([1]);
    expect(target?.kindConfig.arguments).toEqual({ other: 'x', input: '{{output:1:rows.json}}' });
  });

  it('refuses a binding whose dependency would close a cycle', () => {
    expect(withPortBinding([action(1, {}, [2]), action(2)], bind)).toBeNull();
  });

  describe('an output of an agent step that a revising approval of its group re-runs', () => {
    const group = { ref: 'aixle/draft-review-approve@1', instance: 'g1', node: 'draft' };
    const agent: Step = { ...draftStep([], 'Write a draft', 'agent'), id: 1, position: 1, composite: group };
    const approval = (patch: Partial<Step> = {}): Step => ({
      ...draftStep([], 'Review the draft', 'approval'),
      id: 3,
      position: 3,
      dependsOnStepIds: [1],
      kindConfig: { maxRevisions: 3 },
      composite: { ...group, node: 'review' },
      ...patch,
    });
    const draftBind = { from: 1, port: 'draft', file: 'draft.md', to: 2, argument: 'input' };

    it('waits on the approval and still reads the agent step output', () => {
      const next = withPortBinding([agent, action(2), approval()], draftBind);
      const target = next?.find((s) => s.id === 2);
      expect(target?.dependsOnStepIds).toEqual([3]);
      expect(target?.kindConfig.arguments).toEqual({ input: '{{output:1:draft.md}}' });
    });

    it('waits on the agent step when the approval does not revise or is in another group', () => {
      const noRevise = withPortBinding([agent, action(2), approval({ kindConfig: { maxRevisions: 0 } })], draftBind);
      expect(noRevise?.find((s) => s.id === 2)?.dependsOnStepIds).toEqual([1]);
      const elsewhere = withPortBinding([agent, action(2), approval({ composite: null })], draftBind);
      expect(elsewhere?.find((s) => s.id === 2)?.dependsOnStepIds).toEqual([1]);
    });
  });

  it('refuses a binding to itself', () => {
    expect(withPortBinding([action(1), action(2)], { ...bind, from: 2 })).toBeNull();
  });

  it('refuses a Wrapper target, which cannot read step outputs', () => {
    expect(withPortBinding([action(1), action(2, { target: 'wrapper' })], bind)).toBeNull();
  });

  it('refuses a twenty-first output token on one action', () => {
    const arguments_ = Object.fromEntries(
      Array.from({ length: MAX_OUTPUT_TOKENS }, (_, i) => [`a${i}`, `{{output:1:p${i}.json}}`]),
    );
    expect(withPortBinding([action(1), action(2, { arguments: arguments_ })], bind)).toBeNull();
    expect(
      withPortBinding([action(1), action(2, { arguments: arguments_ })], { ...bind, argument: 'a3' }),
    ).not.toBeNull();
  });

  it('counts output tokens nested in arrays and objects towards the cap', () => {
    const nested = { many: Array.from({ length: MAX_OUTPUT_TOKENS }, (_, i) => ({ v: `{{output:1:p${i}.json}}` })) };
    expect(withPortBinding([action(1), action(2, { arguments: nested })], bind)).toBeNull();
  });

  it('names an unsaved step by the key the Save payload uses, so the binding survives Save', () => {
    const draft = [action(-1), action(-2)];
    const next = withPortBinding(draft, { from: -1, port: 'rows', to: -2, argument: 'input' }) as Step[];
    const payload = aggregatePayload({} as never, next).steps;
    const target = payload.find((s) => s.key === 'new-2');
    expect((target?.kindConfig.arguments as Record<string, string>).input).toBe('{{output:new-1:rows.json}}');
    expect(target?.dependsOnStepIds).toEqual(['new-1']);
  });
});

describe('withoutPortBinding', () => {
  it('clears only the argument and keeps the dependency', () => {
    const steps = [action(1), action(2, { arguments: { input: '{{output:1:rows.json}}', other: 'x' } }, [1])];
    const target = withoutPortBinding(steps, 2, 'input').find((s) => s.id === 2);
    expect(target?.kindConfig.arguments).toEqual({ other: 'x' });
    expect(target?.dependsOnStepIds).toEqual([1]);
  });
});

describe('withArgumentLiteral', () => {
  const bound = { output: { step: 1, file: 'rows.json' } };

  it('sets the argument and leaves the other arguments, the dependencies and the port bindings alone', () => {
    const target = { ...action(2, { arguments: { other: 'x', count: 1 } }, [1]), portBindings: { rows: bound } };
    const source = action(1);
    const next = withArgumentLiteral([source, target], 2, 'count', 12);
    const step = next.find((s) => s.id === 2);
    expect(step?.kindConfig.arguments).toEqual({ other: 'x', count: 12 });
    expect(step?.dependsOnStepIds).toEqual([1]);
    expect(step?.portBindings).toEqual({ rows: bound });
    expect(next[0]).toBe(source);
  });

  it('removes the argument when the field is cleared', () => {
    const next = withArgumentLiteral([action(2, { arguments: { other: 'x', count: 1 } })], 2, 'count', undefined);
    expect(next[0].kindConfig.arguments).toStrictEqual({ other: 'x' });
  });

  it('does not overwrite a bound argument', () => {
    const steps = [action(2, { arguments: { input: 'Rows: {{output:1:rows.json}}' } })];
    expect(withArgumentLiteral(steps, 2, 'input', 'typed')).toBe(steps);
    expect(withArgumentLiteral(steps, 2, 'input', undefined)).toBe(steps);
  });

  it('does not overwrite an argument that reads a run input or the context', () => {
    const steps = [action(2, { arguments: { input: '{{context:input.topic}}', key: 'At {{context:period.day}}' } })];
    expect(withArgumentLiteral(steps, 2, 'input', 'typed')).toBe(steps);
    expect(withArgumentLiteral(steps, 2, 'key', undefined)).toBe(steps);
  });

  it('does not write into a Wrapper action', () => {
    const steps = [action(2, { target: 'wrapper' })];
    expect(withArgumentLiteral(steps, 2, 'input', 'typed')).toBe(steps);
  });
});

describe('file links', () => {
  const sources = [{ value: '{{output:12:image.png}}', label: 'image.png' }];

  it('writes the link with its lifetime, and the purpose only when there is one', () => {
    const link = { token: '{{output:12:image.png}}', ttlSeconds: 3600, purpose: ' ' };

    expect(toLinkArgument(link)).toEqual({ $link: '{{output:12:image.png}}', ttl_seconds: 3600 });
    expect(toLinkArgument({ ...link, purpose: 'Post' })).toMatchObject({ purpose: 'Post' });
  });

  it('reads a saved link back and describes it', () => {
    const link = fromLinkArgument({ $link: '{{output:12:image.png}}', ttl_seconds: 86_400 });

    expect(link).toEqual({ token: '{{output:12:image.png}}', ttlSeconds: 86_400, purpose: '' });
    expect(describeFileLink(link!, sources)).toBe('Link to image.png (1 day)');
    expect(describeFileLink({ ...link!, ttlSeconds: 3600 }, sources)).toBe('Link to image.png (1 hour)');
    expect(fromLinkArgument('plain')).toBeNull();
  });

  it('keeps a link out of a text field', () => {
    const fields = fieldsFor({ type: 'object', properties: { media_url: { type: 'string' } } });

    expect(fromArguments({ media_url: { $link: '{{asset:3}}' } }, fields)).toEqual({});
  });

  it('offers the outputs of every earlier step, then the project assets', () => {
    const step = (id: number, name: string, dependsOnStepIds: number[], outputs: string[]) =>
      ({
        id,
        name,
        dependsOnStepIds,
        outputAssetSpecs: outputs.map((file) => ({ name: file, assetType: 'file', required: true, namePattern: null })),
      }) as never;
    const steps = [
      step(1, 'A', [], ['a.png']),
      step(2, 'B', [1], ['b.png']),
      step(3, 'C', [], ['c.png']),
      step(4, 'D', [2], []),
    ];

    expect(fileSources(steps, steps[3], [{ id: 9, name: 'logo.png' }])).toEqual([
      { value: '{{output:1:a.png}}', label: 'a.png' },
      { value: '{{output:2:b.png}}', label: 'b.png' },
      { value: '{{asset:9}}', label: 'logo.png' },
    ]);
  });
});
