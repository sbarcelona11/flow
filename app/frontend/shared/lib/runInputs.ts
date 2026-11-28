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
};

const pad = (n: number) => String(n).padStart(2, '0');

/** What a `datetime-local` field shows for a stored value: the same instant, in the browser's zone. */
export function toLocalInput(value: string): string {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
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
      return [input.name, input.default];
    }),
  );
}

const isBlank = (value: unknown) => value === null || value === undefined || value === '';

export function missingRequired(inputs: RunInput[], values: Record<string, unknown>): string[] {
  return inputs.filter((input) => input.required && isBlank(values[input.name])).map((input) => input.label);
}

/** The values the server gets: blanks left out, a date and time carrying the browser's offset. */
export function payloadValues(
  inputs: RunInput[],
  values: Record<string, RunInputValue>,
): Record<string, RunInputValue> {
  const out: Record<string, RunInputValue> = {};
  for (const input of inputs) {
    const value = values[input.name];
    if (isBlank(value)) continue;
    out[input.name] =
      input.type === 'aixle/datetime@1' && typeof value === 'string' ? withBrowserOffset(value) : (value ?? null);
  }
  return out;
}

/** The server words a field error as "<Label>: <message>". */
export function fieldErrors(inputs: RunInput[], messages: string[]): Record<string, string> {
  const out: Record<string, string> = {};
  for (const message of messages) {
    const input = inputs.find((i) => message.startsWith(`${i.label}: `));
    if (input) out[input.name] = message.slice(input.label.length + 2);
  }
  return out;
}
