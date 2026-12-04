import { NumberInput, Switch, Textarea } from '@mantine/core';
import { DateInput, DateTimePicker } from '@mantine/dates';
import { type KeyboardEvent, useState } from 'react';

import { toLocalInput } from 'shared/lib/runInputs';

import { literalValue, type LiteralWidget, literalWidgetFor } from './inlineSettings';
import classes from './WorkflowCanvas.module.css';

export interface LiteralFieldProps {
  type: string | null;
  value: unknown;
  label: string;
  readOnly: boolean;
  /** The value to store; `undefined` removes the literal. */
  onCommit: (value: unknown) => void;
}

const shownText = (value: unknown) => (value == null ? '' : String(value));

const blank = (raw: string | number) => String(raw).trim() === '';

/** Text and numbers are kept as typed and stored on blur or Enter, so a binding made meanwhile is not overwritten. */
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

  const commit = () => {
    const next = literalValue(widget, draft);
    if (next === undefined && !blank(draft)) {
      setDraft(shownText(value));
      return;
    }
    setDraft(shownText(next));
    if (shownText(next) !== shownText(value)) onCommit(next);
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
        maxLength={4096}
        aria-label={label}
        readOnly={readOnly}
        value={String(draft)}
        onChange={(event) => setDraft(event.currentTarget.value)}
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
export function LiteralField({ type, ...props }: LiteralFieldProps) {
  const widget = literalWidgetFor(type);
  if (widget === null) return <span className={classes.literalHint}>Connect or set in panel</span>;
  return <Field widget={widget} {...props} />;
}
