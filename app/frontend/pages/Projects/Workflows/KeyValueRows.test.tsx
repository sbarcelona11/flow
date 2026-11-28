import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent } from 'test/renderPage';

import { KeyValueRows } from './KeyValueRows';

type Value = Record<string, unknown>;

function Harness({ initial, onChange }: { initial: Value; onChange: (next: Value) => void }) {
  const [value, setValue] = useState<Value>(initial);
  return (
    <>
      <KeyValueRows
        noun="input"
        value={value}
        readOnly={false}
        onChange={(next) => {
          onChange(next);
          setValue(next);
        }}
      />
      <button type="button" onClick={() => setValue({ fresh: 'from outside' })}>
        External change
      </button>
    </>
  );
}

describe('Projects/Workflows/KeyValueRows', () => {
  it('keeps a number, an object and an array it did not edit', async () => {
    const onChange = vi.fn();
    renderPage(
      <Harness initial={{ rows: '{{output:1:rows.json}}', n: 5, o: { a: 1 }, l: [1, 2] }} onChange={onChange} />,
    );

    await userEvent.type(screen.getByRole('textbox', { name: 'Input value 1' }), 'x');

    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ rows: '{{output:1:rows.json}}x', n: 5, o: { a: 1 }, l: [1, 2] });
  });

  it('parses an edited non-string value back when it is JSON, else keeps the text', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={{ n: 5 }} onChange={onChange} />);

    const value = screen.getByRole('textbox', { name: 'Input value 1' });
    expect(value).toHaveValue('5');
    await userEvent.type(value, '0');
    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ n: 50 });
    await userEvent.type(value, 'a');
    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ n: '50a' });
  });

  it('shows the remaining row its own value after the first of two is removed', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={{ a: 'one', b: 'two' }} onChange={onChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'Remove input 1' }));

    expect(screen.getByRole('textbox', { name: 'Input name 1' })).toHaveValue('b');
    expect(screen.getByRole('textbox', { name: 'Input value 1' })).toHaveValue('two');
    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ b: 'two' });
  });

  it('follows a change made from outside, then edits on top of it', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={{ a: 'one' }} onChange={onChange} />);

    await userEvent.click(screen.getByRole('button', { name: 'External change' }));
    expect(screen.getByRole('textbox', { name: 'Input name 1' })).toHaveValue('fresh');

    await userEvent.type(screen.getByRole('textbox', { name: 'Input value 1' }), '!');
    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ fresh: 'from outside!' });
  });

  it('says so when two rows share a name', async () => {
    renderPage(<Harness initial={{ a: '1' }} onChange={vi.fn()} />);

    await userEvent.click(screen.getByRole('button', { name: 'Add input' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Input name 2' }), 'a');

    expect(screen.getByText('Each input needs its own name.')).toBeInTheDocument();
  });

  it('keeps re-parsing a saved non-string value while it is edited', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={{ n: 5 }} onChange={onChange} />);

    const value = screen.getByRole('textbox', { name: 'Input value 1' });
    await userEvent.type(value, '0a');
    await userEvent.type(value, '{Backspace}');
    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ n: 50 });

    await userEvent.clear(value);
    await userEvent.type(value, '7');
    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ n: 7 });
  });

  it('never turns a saved string into a number', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={{ n: '5' }} onChange={onChange} />);

    await userEvent.type(screen.getByRole('textbox', { name: 'Input value 1' }), '0');

    expect(onChange.mock.calls.at(-1)?.[0]).toEqual({ n: '50' });
  });
});
