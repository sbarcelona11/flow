import { NumberInput, Switch, Textarea } from '@mantine/core';
import { DateInput, DateTimePicker } from '@mantine/dates';
import { type KeyboardEvent, useEffect, useRef, useState } from 'react';

import { toLocalInput } from 'shared/lib/runInputs';

import { clipToBytes } from '../portBindings';

import { literalValue, type LiteralWidget, literalWidgetFor } from './inlineSettings';
import classes from './WorkflowCanvas.module.css';

export interface LiteralFieldProps {
  type: string | null;
  value: unknown;
  label: string;
  readOnly: boolean;
  /** The value to store; `undefined` removes the literal. */
  onCommit: (value: unknown) => void;
  /** Shown instead of a field for a type that takes no typed value. */
  hint?: string;
}

export const PANEL_HINT = 'Connect or set in panel';

export const LiteralHint = ({ text }: { text: string }) => <span className={classes.literalHint}>{text}</span>;

const shownText = (value: unknown) => (value == null ? '' : String(value));

const blank = (raw: string | number) => String(raw).trim() === '';

/**
 * Text and numbers are kept as typed and stored on blur or Enter, so a binding made meanwhile is not overwritten.
 * A field removed while it holds a changed draft (the canvas zoomed out, the node lost its hover) gets no blur, so
 * the draft is stored when it unmounts; the canvas refuses it for an input bound meanwhile.
 */
function TypedField({
  widget,
  value,
  label,
  readOnly,
  onCommit,
}: Omit<LiteralFieldProps, 'type'> & { widget: 'text' | 'number' | 'integer' }) {
  const [draft, setDraft] = useState<string | number>(shownText(value));
  const [seen, setSeen] = useState(value);
  if (!Object.is(seen, value)) {
    setSeen(value);
    setDraft(shownText(value));
  }

  const settled = (raw: string | number, stored: unknown) => {
    const next = literalValue(widget, raw);
    if (next === undefined && !blank(raw)) return { next, keep: false };
    return { next, keep: shownText(next) !== shownText(stored) };
  };

  const sent = useRef<string | null>(null);
  const latest = useRef({ draft, value, onCommit, settled });
  useEffect(() => {
    latest.current = { draft, value, onCommit, settled };
  });
  useEffect(
    () => () => {
      const { draft: raw, value: stored, onCommit: store, settled: settle } = latest.current;
      const { next, keep } = settle(raw, stored);
      if (keep && shownText(next) !== sent.current) store(next);
    },
    [],
  );

  const commit = () => {
    const { next, keep } = settled(draft, value);
    if (next === undefined && !blank(draft)) {
      setDraft(shownText(value));
      return;
    }
    setDraft(shownText(next));
    if (!keep) return;
    sent.current = shownText(next);
    onCommit(next);
  };
  const onKeyDown = (event: KeyboardEvent<HTMLElement>) => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    commit();
  };

  if (widget === 'text') {
    return (
      <Textarea
        size="xs"
        autosize
        minRows={1}
        maxRows={4}
        aria-label={label}
        readOnly={readOnly}
        value={String(draft)}
        onChange={(event) => setDraft(clipToBytes(event.currentTarget.value))}
        onBlur={commit}
        onKeyDown={onKeyDown}
      />
    );
  }
  return (
    <NumberInput
      size="xs"
      hideControls
      allowDecimal={widget === 'number'}
      aria-label={label}
      readOnly={readOnly}
      value={draft}
      onChange={setDraft}
      onBlur={commit}
      onKeyDown={onKeyDown}
    />
  );
}

function Field({ widget, ...props }: Omit<LiteralFieldProps, 'type'> & { widget: Exclude<LiteralWidget, null> }) {
  const { value, label, readOnly, onCommit } = props;
  switch (widget) {
    case 'text':
    case 'number':
    case 'integer':
      return <TypedField widget={widget} {...props} />;
    case 'switch':
      return (
        <Switch
          size="xs"
          aria-label={label}
          disabled={readOnly}
          checked={value === true || value === 'true'}
          onChange={(event) => onCommit(literalValue('switch', event.currentTarget.checked))}
        />
      );
    case 'date':
      return (
        <DateInput
          size="xs"
          clearable
          valueFormat="YYYY-MM-DD"
          aria-label={label}
          readOnly={readOnly}
          value={typeof value === 'string' ? value : null}
          onChange={(next) => onCommit(literalValue('date', next))}
        />
      );
    case 'datetime':
      return (
        <DateTimePicker
          size="xs"
          clearable
          valueFormat="YYYY-MM-DD HH:mm"
          aria-label={label}
          readOnly={readOnly}
          value={typeof value === 'string' ? toLocalInput(value) : null}
          onChange={(next) => onCommit(literalValue('datetime', next))}
        />
      );
  }
}

/** The typed value of an unconnected input, in the widget its port type takes. */
export function LiteralField({ type, hint = PANEL_HINT, ...props }: LiteralFieldProps) {
  const widget = literalWidgetFor(type);
  if (widget === null) return <LiteralHint text={hint} />;
  return <Field widget={widget} {...props} />;
}
