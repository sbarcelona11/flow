import { Checkbox, MultiSelect } from '@mantine/core';

export interface Reviewer {
  type: 'user' | 'team';
  id: number;
}

export interface ReviewerOptions {
  users: { id: number; name: string }[];
  teams: { id: number; name: string }[];
}

interface Props {
  value: Reviewer[];
  notify: boolean;
  options: ReviewerOptions | undefined;
  readOnly: boolean;
  /** False where the email setting is not the person's to change (the template's checklist keeps what the package set). */
  showNotify?: boolean;
  onChange: (next: { reviewers: Reviewer[]; notify: boolean }) => void;
}

const encode = (reviewer: Reviewer) => `${reviewer.type}:${reviewer.id}`;

export function reviewerLabel(reviewer: Reviewer, options: ReviewerOptions | undefined): string {
  if (reviewer.type === 'team') {
    const team = options?.teams.find((t) => t.id === reviewer.id);
    return team ? `Team: ${team.name}` : 'someone';
  }
  return options?.users.find((u) => u.id === reviewer.id)?.name ?? 'someone';
}

export function ApprovalReviewersField({ value, notify, options, readOnly, showNotify = true, onChange }: Props) {
  const data = [
    ...(options?.users ?? []).map((u) => ({ value: `user:${u.id}`, label: u.name })),
    ...(options?.teams ?? []).map((t) => ({ value: `team:${t.id}`, label: `Team: ${t.name}` })),
  ];
  // A reviewer the picker no longer offers stays selected, labelled "someone", until the author removes it.
  const known = new Set(data.map((d) => d.value));
  const unknown = value.filter((r) => !known.has(encode(r)));
  const items = [...data, ...unknown.map((r) => ({ value: encode(r), label: reviewerLabel(r, options) }))];

  const change = (values: string[]) => {
    const reviewers = values.map((v): Reviewer => {
      const [type, id] = v.split(':');
      return { type: type === 'team' ? 'team' : 'user', id: Number(id) };
    });
    onChange({ reviewers, notify });
  };

  return (
    <div style={{ marginTop: 10 }}>
      <MultiSelect
        label="Who can decide"
        description="Without reviewers, the person who started the run or a company admin decides. With reviewers, only they or a company admin can."
        data={items}
        value={value.map(encode)}
        onChange={change}
        searchable
        clearable
        disabled={readOnly}
        placeholder={value.length === 0 ? 'The person who started the run' : undefined}
      />
      {showNotify && value.length > 0 && (
        <Checkbox
          mt={8}
          label="Email them when the approval opens"
          checked={notify}
          disabled={readOnly}
          onChange={(e) => onChange({ reviewers: value, notify: e.currentTarget.checked })}
        />
      )}
    </div>
  );
}
