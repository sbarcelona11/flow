import type { Step } from '@/types/generated';

import { scanReferences } from 'shared/lib/references';
import { toLocalInput, withBrowserOffset } from 'shared/lib/runInputs';

import { portLook } from './portFamily';

export type InlineSetting = 'wait' | 'approvalTimeout' | 'transformFormat' | 'httpTimeout';

export interface InlineExtras {
  expressionLine?: string;
  reviewersSummary?: string;
}

export const firstExpressionLine = (expression: string | undefined) =>
  (expression ?? '')
    .split('\n')
    .find((line) => line.trim())
    ?.trim();

function reviewersSummary(count: number): string {
  if (count === 0) return 'No reviewers';
  return `Reviewers: ${count}`;
}

/** The settings a node edits on the canvas, and the read-only lines that open the panel. */
export function inlineSettingsFor(step: Step): { settings: InlineSetting[]; extras: InlineExtras } {
  const config = step.kindConfig;
  if (step.kind === 'wait') return { settings: ['wait'], extras: {} };
  if (step.kind === 'approval') {
    return {
      settings: ['approvalTimeout'],
      extras: { reviewersSummary: reviewersSummary(config.reviewers?.length ?? 0) },
    };
  }
  if (step.kind === 'action' && !config.block) {
    if (config.target === 'transform') {
      return {
        settings: ['transformFormat'],
        extras: { expressionLine: firstExpressionLine(config.expression) ?? 'No expression yet' },
      };
    }
    if (config.target === 'http_request') return { settings: ['httpTimeout'], extras: {} };
  }
  return { settings: [], extras: {} };
}

export type LiteralWidget = 'text' | 'number' | 'integer' | 'switch' | 'date' | 'datetime' | null;

const TIME_WIDGETS: Record<string, LiteralWidget> = {
  'aixle/date@1': 'date',
  'aixle/datetime@1': 'datetime',
  'aixle/period@1': 'text',
};

/** The widget an unconnected input of `type` gets; `null` leaves it to a connection or the panel. */
export function literalWidgetFor(type: string | null): LiteralWidget {
  const { family, list } = portLook(type);
  if (list) return null;
  switch (family) {
    case 'text':
      return 'text';
    case 'number':
      return type?.trim() === 'aixle/integer@1' ? 'integer' : 'number';
    case 'boolean':
      return 'switch';
    case 'time':
      return TIME_WIDGETS[type?.trim() ?? ''] ?? null;
    default:
      return null;
  }
}

type LiteralInput = string | number | boolean | Date | null;

const pad = (n: number) => String(n).padStart(2, '0');

const localDate = (date: Date) => `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;

function numberOf(raw: LiteralInput): number | undefined {
  if (raw === null || typeof raw === 'boolean' || raw instanceof Date) return undefined;
  if (typeof raw === 'string' && raw.trim() === '') return undefined;
  const number = Number(raw);
  return Number.isFinite(number) ? number : undefined;
}

function dateOf(raw: LiteralInput): string | undefined {
  if (raw instanceof Date) return Number.isNaN(raw.getTime()) ? undefined : localDate(raw);
  if (typeof raw !== 'string') return undefined;
  return /^\d{4}-\d{2}-\d{2}/.exec(raw.trim())?.[0];
}

function dateTimeOf(raw: LiteralInput): string | undefined {
  let local: string | undefined;
  if (raw instanceof Date) local = Number.isNaN(raw.getTime()) ? undefined : toLocalInput(raw.toISOString());
  else if (typeof raw === 'string') local = /^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(:\d{2})?/.exec(raw.trim())?.[0];
  if (!local) return undefined;
  return withBrowserOffset(local.replace(' ', 'T'));
}

const readsAsBinding = (text: string) => scanReferences(text).some((ref) => ref.kind === 'output');

/**
 * The JSON value a literal widget stores; `undefined` removes the literal, or refuses text holding an output token,
 * which would read as a binding and lock the field. A switch stores false rather than removing its literal.
 */
export function literalValue(widget: Exclude<LiteralWidget, null>, raw: LiteralInput): unknown {
  switch (widget) {
    case 'text': {
      const text = typeof raw === 'string' ? raw.trim() : raw === null ? '' : String(raw);
      return text === '' || readsAsBinding(text) ? undefined : text;
    }
    case 'number':
      return numberOf(raw);
    case 'integer': {
      const number = numberOf(raw);
      return number === undefined ? undefined : Math.round(number);
    }
    case 'switch':
      return raw === true || raw === 'true';
    case 'date':
      return dateOf(raw);
    case 'datetime':
      return dateTimeOf(raw);
  }
}
