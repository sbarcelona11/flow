import '@testing-library/jest-dom/vitest';
import { useState } from 'react';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent } from 'test/renderPage';

import { ApprovalReviewersField, type Reviewer, type ReviewerOptions } from './ApprovalReviewersField';

const options: ReviewerOptions = {
  users: [
    { id: 5, name: 'Ana' },
    { id: 6, name: 'Ben' },
  ],
  teams: [{ id: 2, name: 'Legal' }],
};

function Harness({
  initial = [],
  notify = true,
  readOnly = false,
  onChange,
}: {
  initial?: Reviewer[];
  notify?: boolean;
  readOnly?: boolean;
  onChange: (next: { reviewers: Reviewer[]; notify: boolean }) => void;
}) {
  const [value, setValue] = useState(initial);
  const [email, setEmail] = useState(notify);
  return (
    <ApprovalReviewersField
      value={value}
      notify={email}
      options={options}
      readOnly={readOnly}
      onChange={(next) => {
        setValue(next.reviewers);
        setEmail(next.notify);
        onChange(next);
      }}
    />
  );
}

describe('Projects/Workflows/ApprovalReviewersField', () => {
  it('picks a person and a team and keeps notify on by default', async () => {
    const onChange = vi.fn();
    renderPage(<Harness onChange={onChange} />);

    await userEvent.click(screen.getByRole('combobox', { name: 'Who can decide' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Ana' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Team: Legal' }));

    expect(onChange).toHaveBeenLastCalledWith({
      reviewers: [
        { type: 'user', id: 5 },
        { type: 'team', id: 2 },
      ],
      notify: true,
    });
    expect(screen.getByRole('checkbox', { name: 'Email them when the approval opens' })).toBeChecked();
  });

  it('clearing reviewers hides the email option', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={[{ type: 'user', id: 5 }]} onChange={onChange} />);

    expect(screen.getByRole('checkbox', { name: 'Email them when the approval opens' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('combobox', { name: 'Who can decide' }));
    await userEvent.keyboard('{Backspace}');

    expect(onChange).toHaveBeenLastCalledWith({ reviewers: [], notify: true });
    expect(screen.queryByRole('checkbox', { name: 'Email them when the approval opens' })).not.toBeInTheDocument();
  });

  it('turns the email off and explains who decides', async () => {
    const onChange = vi.fn();
    renderPage(<Harness initial={[{ type: 'user', id: 5 }]} onChange={onChange} />);

    await userEvent.click(screen.getByRole('checkbox', { name: 'Email them when the approval opens' }));

    expect(onChange).toHaveBeenLastCalledWith({ reviewers: [{ type: 'user', id: 5 }], notify: false });
    expect(
      screen.getByText(
        'Without reviewers, the person who started the run or a company admin decides. With reviewers, only they or a company admin can.',
      ),
    ).toBeInTheDocument();
  });

  it('leaves the email option out when the caller does not own it', () => {
    renderPage(
      <ApprovalReviewersField
        value={[{ type: 'user', id: 5 }]}
        notify
        options={options}
        readOnly={false}
        showNotify={false}
        onChange={vi.fn()}
      />,
    );

    expect(screen.queryByRole('checkbox', { name: 'Email them when the approval opens' })).not.toBeInTheDocument();
  });

  it('shows a reviewer who is no longer offered as someone, and keeps it', () => {
    renderPage(<Harness initial={[{ type: 'user', id: 99 }]} onChange={vi.fn()} />);

    expect(screen.getAllByText('someone').length).toBeGreaterThan(0);
  });
});
