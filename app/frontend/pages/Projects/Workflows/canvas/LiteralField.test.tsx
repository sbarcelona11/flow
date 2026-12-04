import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { fireEvent, renderPage, screen, userEvent } from 'test/renderPage';

import { LiteralField } from './LiteralField';

const LABEL = 'Value for topic of Write';

const show = (type: string | null, value: unknown, onCommit = vi.fn()) => {
  const view = renderPage(
    <LiteralField type={type} value={value} label={LABEL} readOnly={false} onCommit={onCommit} />,
  );
  return { onCommit, view };
};

describe('Projects/Workflows/canvas/LiteralField', () => {
  it('commits trimmed text on blur and on Enter, not on each keystroke', async () => {
    const { onCommit } = show('aixle/string@1', undefined);
    const field = screen.getByRole('textbox', { name: LABEL });

    await userEvent.type(field, '  Acme  ');
    expect(onCommit).not.toHaveBeenCalled();
    fireEvent.blur(field);
    expect(onCommit).toHaveBeenLastCalledWith('Acme');

    await userEvent.type(field, ' Corp{Enter}');
    expect(onCommit).toHaveBeenLastCalledWith('Acme Corp');
    expect(field).toHaveValue('Acme Corp');
  });

  it('removes the literal when the field is emptied and leaves an unchanged one alone', async () => {
    const { onCommit } = show('aixle/string@1', 'Acme');
    const field = screen.getByRole('textbox', { name: LABEL });

    fireEvent.blur(field);
    expect(onCommit).not.toHaveBeenCalled();
    await userEvent.clear(field);
    fireEvent.blur(field);

    expect(onCommit).toHaveBeenCalledWith(undefined);
  });

  it('refuses text that would read as a binding and shows the stored value again', async () => {
    const { onCommit } = show('aixle/string@1', 'Acme');
    const field = screen.getByRole('textbox', { name: LABEL });

    await userEvent.clear(field);
    await userEvent.type(field, '{{{{output:new-1:rows.json}}{Enter}');

    expect(onCommit).not.toHaveBeenCalled();
    expect(field).toHaveValue('Acme');
  });

  it('shows a value changed elsewhere', () => {
    const { view, onCommit } = show('aixle/string@1', 'Acme');
    view.rerender(
      <LiteralField type="aixle/string@1" value="Globex" label={LABEL} readOnly={false} onCommit={onCommit} />,
    );

    expect(screen.getByRole('textbox', { name: LABEL })).toHaveValue('Globex');
  });

  it('stores a number as a number and rounds an integer', async () => {
    const { onCommit } = show('aixle/number@1', undefined);
    await userEvent.type(screen.getByRole('textbox', { name: LABEL }), '12.5{Enter}');
    expect(onCommit).toHaveBeenLastCalledWith(12.5);

    const integer = vi.fn();
    show('aixle/integer@1', 3, integer);
    const field = screen.getAllByRole('textbox', { name: LABEL })[1];
    await userEvent.clear(field);
    await userEvent.type(field, '7');
    fireEvent.blur(field);
    expect(integer).toHaveBeenLastCalledWith(7);
  });

  it('leaves a number stored as text alone when it is unchanged', () => {
    const { onCommit } = show('aixle/number@1', '12');

    fireEvent.blur(screen.getByRole('textbox', { name: LABEL }));

    expect(onCommit).not.toHaveBeenCalled();
  });

  it('commits a switch on change', async () => {
    const { onCommit } = show('aixle/boolean@1', undefined);

    await userEvent.click(screen.getByRole('switch', { name: LABEL }));

    expect(onCommit).toHaveBeenCalledWith(true);
  });

  it('shows a stored date and commits a picked one on change', async () => {
    const { onCommit } = show('aixle/date@1', '2026-12-04');

    await userEvent.click(screen.getByRole('textbox', { name: LABEL }));
    await userEvent.click(await screen.findByRole('button', { name: '10 December 2026' }));

    expect(onCommit).toHaveBeenCalledWith('2026-12-10');
  });

  it('says Connect or set in panel for a port that takes no typed value', () => {
    show('aixle/record@1', undefined);

    expect(screen.getByText('Connect or set in panel')).toBeInTheDocument();
    expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
  });

  it('says the hint it is given for a port that takes no typed value', () => {
    renderPage(
      <LiteralField
        type="aixle/record@1"
        value={undefined}
        label={LABEL}
        readOnly={false}
        hint="Connect or set from the input's menu"
        onCommit={vi.fn()}
      />,
    );

    expect(screen.getByText("Connect or set from the input's menu")).toBeInTheDocument();
  });

  it('stores a changed draft when the field goes away without a blur', async () => {
    const { onCommit, view } = show('aixle/string@1', 'Acme');
    await userEvent.type(screen.getByRole('textbox', { name: LABEL }), ' Corp');

    view.unmount();

    expect(onCommit).toHaveBeenCalledExactlyOnceWith('Acme Corp');
  });

  it('stores nothing more when the field goes away after its value was stored', async () => {
    const { onCommit, view } = show('aixle/string@1', 'Acme');
    await userEvent.type(screen.getByRole('textbox', { name: LABEL }), ' Corp{Enter}');

    view.unmount();

    expect(onCommit).toHaveBeenCalledExactlyOnceWith('Acme Corp');
  });

  it('keeps typed text within 4 KB counted in bytes', async () => {
    const { onCommit } = show('aixle/string@1', undefined);
    await userEvent.click(screen.getByRole('textbox', { name: LABEL }));
    await userEvent.paste('é'.repeat(2100));
    await userEvent.keyboard('{Enter}');

    expect(onCommit).toHaveBeenCalledExactlyOnceWith('é'.repeat(2048));
  });
});
