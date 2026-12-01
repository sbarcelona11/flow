import type { Workflow } from '@/types/generated';

export type RunInput = Workflow['runInputs'][number];

export type RunInputValue = string | number | boolean | null;

export const RUN_INPUT_TYPE_LABELS: Record<RunInput['type'], string> = {
  'aixle/string@1': 'Text',
  'aixle/number@1': 'Number',
  'aixle/integer@1': 'Whole number',
  'aixle/boolean@1': 'Yes or no',
  'aixle/date@1': 'Date',
  'aixle/datetime@1': 'Date and time',
  'aixle/record@1': 'Record (JSON object)',
};

export const RECORD_HELP = 'A JSON object, like {"name": "Acme"}';

const pad = (n: number) => String(n).padStart(2, '0');

/** What a `datetime-local` field shows for a stored value: the same instant, in the browser's zone. */
export function toLocalInput(value: string): string {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}${date.getSeconds() ? `:${pad(date.getSeconds())}` : ''}`;
}

/** The browser's offset at that moment, which the server requires on a date and time. */
export function withBrowserOffset(local: string): string {
  const date = new Date(local);
  if (Number.isNaN(date.getTime())) return local;
  const minutes = -date.getTimezoneOffset();
  const sign = minutes < 0 ? '-' : '+';
  const abs = Math.abs(minutes);
  return `${local}${local.length === 16 ? ':00' : ''}${sign}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`;
}

export function initialValues(inputs: RunInput[]): Record<string, RunInputValue> {
  return Object.fromEntries(
    inputs.map((input): [string, RunInputValue] => {
      if (input.default == null) return [input.name, input.type === 'aixle/boolean@1' ? false : null];
      if (input.type === 'aixle/datetime@1' && typeof input.default === 'string') {
        return [input.name, toLocalInput(input.default)];
      }
      if (input.type === 'aixle/record@1' && typeof input.default === 'object') {
        return [input.name, JSON.stringify(input.default, null, 2)];
      }
      return [input.name, input.default as RunInputValue];
    }),
  );
}

export const MAX_RUN_INPUTS = 20;

const isBlank = (value: unknown) => value === null || value === undefined || value === '';

const isNumeric = (input: RunInput) => input.type === 'aixle/number@1' || input.type === 'aixle/integer@1';

/** A number field keeps what was typed, so "1." and "-" survive the typing. */
const parsedNumber = (value: unknown): number | null => {
  if (typeof value === 'number') return Number.isFinite(value) ? value : null;
  if (typeof value !== 'string' || value.trim() === '') return null;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : null;
};

const hasValue = (input: RunInput, value: unknown) =>
  isNumeric(input) ? parsedNumber(value) !== null : !isBlank(value);

export function missingRequired(inputs: RunInput[], values: Record<string, unknown>): string[] {
  return inputs.filter((input) => input.required && !hasValue(input, values[input.name])).map((input) => input.label);
}

export function invalidNumbers(inputs: RunInput[], values: Record<string, unknown>): string[] {
  return inputs
    .filter((input) => isNumeric(input) && !isBlank(values[input.name]) && parsedNumber(values[input.name]) === null)
    .map((input) => input.label);
}

/** The values the server gets: blanks left out, a date and time carrying the browser's offset. */
export function payloadValues(
  inputs: RunInput[],
  values: Record<string, RunInputValue>,
): Record<string, RunInputValue> {
  const out: Record<string, RunInputValue> = {};
  for (const input of inputs) {
    const value = values[input.name];
    if (!hasValue(input, value)) continue;
    if (isNumeric(input)) out[input.name] = parsedNumber(value);
    else if (input.type === 'aixle/datetime@1' && typeof value === 'string') out[input.name] = withBrowserOffset(value);
    else out[input.name] = value ?? null;
  }
  return out;
}

/**
 * The server words a field error as "<Label>: <message>" and enforces unique names, not labels. A message goes
 * to a field only when exactly one input has the longest matching label; the rest are listed in the form.
 */
export function fieldErrors(
  inputs: RunInput[],
  messages: string[],
): { byName: Record<string, string>; rest: string[] } {
  const byName: Record<string, string> = {};
  const rest: string[] = [];
  for (const message of messages) {
    const matches = inputs.filter((i) => message.startsWith(`${i.label}: `));
    const longest = Math.max(0, ...matches.map((i) => i.label.length));
    const best = matches.filter((i) => i.label.length === longest);
    if (best.length === 1) byName[best[0].name] = message.slice(longest + 2);
    else rest.push(message);
  }
  return { byName, rest };
}
