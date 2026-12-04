import type { Step } from '@/types/generated';

import { outputTokens, readsReference, revisingApprovalOf, stepKey, withDependency } from './builderDraft';

export { ACTION_EFFECTS, type ActionEffect, allowedEffects } from 'shared/lib/actionEffects';

export type FieldType = 'string' | 'number' | 'integer' | 'boolean' | 'enum' | 'json';

export interface Field {
  name: string;
  type: FieldType;
  required: boolean;
  description: string | null;
  options: string[];
}

type Values = Record<string, string>;

const SCALAR_TYPES = ['string', 'number', 'integer', 'boolean'] as const;

function fieldType(property: Record<string, unknown>): FieldType {
  const type = property.type;
  if (Array.isArray(property.enum) && property.enum.every((option) => typeof option === 'string')) return 'enum';
  return SCALAR_TYPES.find((scalar) => scalar === type) ?? 'json';
}

export function fieldsFor(inputSchema: Record<string, unknown>): Field[] {
  const properties = inputSchema.properties;
  if (typeof properties !== 'object' || properties === null) return [];
  const required = Array.isArray(inputSchema.required) ? inputSchema.required : [];

  return Object.entries(properties).map(([name, raw]) => {
    const property = typeof raw === 'object' && raw !== null ? (raw as Record<string, unknown>) : {};
    const type = fieldType(property);
    return {
      name,
      type,
      required: required.includes(name),
      description: typeof property.description === 'string' ? property.description : null,
      options: type === 'enum' ? (property.enum as string[]) : [],
    };
  });
}

function parsed(field: Field, value: string): unknown {
  const text = value.trim();
  if (field.type === 'number' || field.type === 'integer') {
    const number = Number(text);
    return Number.isFinite(number) ? number : value;
  }
  if (field.type === 'boolean') return text === 'true' ? true : text === 'false' ? false : value;
  if (field.type === 'json') {
    try {
      return JSON.parse(text);
    } catch {
      return value;
    }
  }
  return value;
}

export function toArguments(values: Values, fields: Field[]): Record<string, unknown> {
  const args: Record<string, unknown> = {};
  for (const field of fields) {
    const value = values[field.name];
    if (value === undefined || value.trim() === '') continue;
    args[field.name] = parsed(field, value);
  }
  return args;
}

export function fromArguments(args: Record<string, unknown>, fields: Field[]): Values {
  const values: Values = {};
  for (const field of fields) {
    const value = args[field.name];
    if (value === undefined || value === null) continue;
    if (field.type !== 'json' && isFileLink(value)) continue;
    values[field.name] =
      typeof value === 'string' ? value : field.type === 'json' ? JSON.stringify(value, null, 2) : String(value);
  }
  return values;
}

/** An argument value the pipeline replaces with a temporary public URL of a file when the call is sent. */
const LINK_KEY = '$link';

export const LINK_LIFETIMES = [
  { seconds: 3600, label: '1 hour' },
  { seconds: 86_400, label: '1 day' },
  { seconds: 604_800, label: '7 days' },
] as const;

export const DEFAULT_LINK_SECONDS = LINK_LIFETIMES[0].seconds;

export interface FileLink {
  token: string;
  ttlSeconds: number;
  purpose: string;
}

export interface FileSource {
  value: string;
  label: string;
}

export const isFileLink = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value) && LINK_KEY in value;

export function toLinkArgument({ token, ttlSeconds, purpose }: FileLink): Record<string, unknown> {
  const text = purpose.trim();
  return { [LINK_KEY]: token, ttl_seconds: ttlSeconds, ...(text ? { purpose: text } : {}) };
}

export function fromLinkArgument(value: unknown): FileLink | null {
  if (!isFileLink(value) || typeof value[LINK_KEY] !== 'string') return null;
  const ttl = value.ttl_seconds;
  return {
    token: value[LINK_KEY],
    ttlSeconds: typeof ttl === 'number' ? ttl : DEFAULT_LINK_SECONDS,
    purpose: typeof value.purpose === 'string' ? value.purpose : '',
  };
}

export function describeFileLink(link: FileLink, sources: FileSource[]): string {
  const source = sources.find((candidate) => candidate.value === link.token);
  const name = source?.label ?? link.token;
  const lifetime =
    LINK_LIFETIMES.find((option) => option.seconds === link.ttlSeconds)?.label ?? `${link.ttlSeconds} seconds`;
  return `Link to ${name} (${lifetime})`;
}

type SourceStep = Pick<Step, 'id' | 'name' | 'dependsOnStepIds' | 'outputAssetSpecs'>;

function upstreamOf(steps: SourceStep[], step: SourceStep): SourceStep[] {
  const seen = new Set<number>();
  const queue = [...step.dependsOnStepIds];
  while (queue.length > 0) {
    const id = queue.pop() as number;
    if (seen.has(id)) continue;
    seen.add(id);
    queue.push(...(steps.find((candidate) => candidate.id === id)?.dependsOnStepIds ?? []));
  }
  return steps.filter((candidate) => seen.has(candidate.id));
}

/** The files a link can point at: what earlier steps write, then the project's own assets. */
export function fileSources(
  steps: SourceStep[],
  step: SourceStep,
  assets: { id: number; name: string }[],
): FileSource[] {
  const outputs = upstreamOf(steps, step).flatMap((upstream) =>
    upstream.outputAssetSpecs
      .filter((spec) => !spec.namePattern && spec.name)
      .map((spec) => ({ value: `{{output:${stepKey(upstream.id)}:${spec.name}}}`, label: spec.name })),
  );
  return [...outputs, ...assets.map((asset) => ({ value: `{{asset:${asset.id}}}`, label: asset.name }))];
}

/** The server rejects an action with more output tokens than this (`Actions::Arguments`). */
export const MAX_OUTPUT_TOKENS = 20;

export interface PortBinding {
  from: number;
  port: string;
  to: number;
  argument: string;
  /** The output file when it is not `<port>.json`, as for a composite block's out port. */
  file?: string;
}

const outputTokenCount = (args: Record<string, unknown>, except: string) =>
  Object.entries(args).reduce(
    (count, [name, value]) => (name === except ? count : count + outputTokens(value).length),
    0,
  );

/**
 * The steps with `argument` of `to` fed by `from`'s `port`, and `to` running after `from`; `null` when the
 * dependency is refused, the target is a Wrapper (it cannot read outputs) or the action is out of tokens.
 * Port types are not compared: the server's data-flow check does that.
 */
export function withPortBinding(steps: Step[], { from, port, to, argument, file }: PortBinding): Step[] | null {
  const target = steps.find((s) => s.id === to);
  if (!target || target.kindConfig.target === 'wrapper') return null;
  const args = target.kindConfig.arguments ?? {};
  if (outputTokenCount(args, argument) >= MAX_OUTPUT_TOKENS) return null;
  if (from === to) return null;
  const waitOn = revisingApprovalOf(steps, from) ?? from;
  const ordered = target.dependsOnStepIds.includes(waitOn) ? steps : withDependency(steps, to, waitOn);
  if (!ordered) return null;
  const token = `{{output:${stepKey(from)}:${file ?? `${port}.json`}}}`;
  return ordered.map((s) =>
    s.id === to ? { ...s, kindConfig: { ...s.kindConfig, arguments: { ...args, [argument]: token } } } : s,
  );
}

/**
 * The steps with a typed value in `argument` of `stepId`, or the key removed when `value` is `undefined`.
 * Unchanged for a Wrapper target or an argument that reads any reference (an output, the run's context or a run input).
 */
export function withArgumentLiteral(steps: Step[], stepId: number, argument: string, value: unknown): Step[] {
  const target = steps.find((s) => s.id === stepId);
  if (!target || target.kindConfig.target === 'wrapper') return steps;
  const args = target.kindConfig.arguments ?? {};
  if (readsReference(args[argument])) return steps;
  const next =
    value === undefined
      ? Object.fromEntries(Object.entries(args).filter(([name]) => name !== argument))
      : { ...args, [argument]: value };
  return steps.map((s) => (s.id === stepId ? { ...s, kindConfig: { ...s.kindConfig, arguments: next } } : s));
}

/** The steps with `argument` of `stepId` cleared; the dependency stays, it may serve other arguments or be wanted anyway. */
export function withoutPortBinding(steps: Step[], stepId: number, argument: string): Step[] {
  return steps.map((s) => {
    if (s.id !== stepId || !s.kindConfig.arguments || !(argument in s.kindConfig.arguments)) return s;
    const rest = Object.fromEntries(Object.entries(s.kindConfig.arguments).filter(([name]) => name !== argument));
    return { ...s, kindConfig: { ...s.kindConfig, arguments: rest } };
  });
}
