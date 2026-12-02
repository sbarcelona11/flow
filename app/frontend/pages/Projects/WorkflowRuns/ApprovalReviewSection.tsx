import { Link, router } from '@inertiajs/react';
import { Anchor, Button, Checkbox, Group, Paper, Stack, Text } from '@mantine/core';
import { useState } from 'react';

import { itemLabel } from './itemLabel';

export interface ApprovalReviewPreview {
  name: string;
  kind: 'text' | 'image' | 'file';
  excerpt: string | null;
  imageUrl: string | null;
}

export interface ApprovalReview {
  index: number;
  key: string;
  childRunId: number;
  childRunPath: string;
  approvalStepRunId: number;
  stepName: string;
  canDecide: boolean;
  refusal: string | null;
  token: string;
  preview: ApprovalReviewPreview[];
}

interface Props {
  reviews: ApprovalReview[];
  /** The For each's step run, and where the selected items are posted. */
  stepRunId: number;
  submitPath: string;
}

function Preview({ item, label }: { item: ApprovalReviewPreview; label: string }) {
  if (item.kind === 'image' && item.imageUrl) {
    return (
      <img
        src={item.imageUrl}
        alt={`${item.name} of ${label}`}
        loading="lazy"
        style={{ maxWidth: 240, maxHeight: 160, objectFit: 'contain' }}
      />
    );
  }
  return (
    <div>
      <Text size="xs" c="dimmed">
        {item.name}
      </Text>
      {item.kind === 'text' && item.excerpt && (
        <Text component="pre" size="xs" m={0} style={{ whiteSpace: 'pre-wrap', maxHeight: 160, overflow: 'auto' }}>
          {item.excerpt}
        </Text>
      )}
    </div>
  );
}

/** The approvals a For each waits on, one row each, to read and approve together: only the ticked rows are sent. */
export function ApprovalReviewSection({ reviews, stepRunId, submitPath }: Props) {
  const [touched, setTouched] = useState<Record<number, boolean>>({});
  const [submitting, setSubmitting] = useState(false);
  if (reviews.length === 0) return null;

  const isChecked = (review: ApprovalReview) => review.canDecide && (touched[review.approvalStepRunId] ?? true);
  const selected = reviews.filter(isChecked);
  const decidable = reviews.filter((review) => review.canDecide);

  const selectAll = () =>
    setTouched((current) => ({
      ...current,
      ...Object.fromEntries(decidable.map((review) => [review.approvalStepRunId, true])),
    }));

  const submit = () => {
    setSubmitting(true);
    router.post(
      submitPath,
      {
        step_run_id: stepRunId,
        items: selected.map((review) => ({ approval_step_run_id: review.approvalStepRunId, token: review.token })),
      },
      { preserveScroll: true, onFinish: () => setSubmitting(false) },
    );
  };

  return (
    <Stack gap="xs" component="section" aria-label="Review approvals">
      <Group justify="space-between">
        <Text size="sm" fw={500}>
          Review approvals
        </Text>
        <Group gap="xs">
          <Button size="compact-sm" variant="default" disabled={decidable.length === 0} onClick={selectAll}>
            Select all I can decide
          </Button>
          <Button size="compact-sm" disabled={selected.length === 0 || submitting} onClick={submit}>
            {`Approve ${selected.length} selected`}
          </Button>
        </Group>
      </Group>
      <Stack component="ul" gap="xs" m={0} p={0} style={{ listStyle: 'none' }}>
        {reviews.map((review) => {
          const label = itemLabel(review);
          const refusalId = `approval-refusal-${review.approvalStepRunId}`;
          return (
            <Paper key={review.approvalStepRunId} withBorder p="xs" component="li">
              <Stack gap={4}>
                <Group justify="space-between" wrap="nowrap">
                  <Checkbox
                    size="sm"
                    checked={isChecked(review)}
                    disabled={!review.canDecide}
                    aria-describedby={review.refusal ? refusalId : undefined}
                    label={`${label} · ${review.stepName}`}
                    onChange={(event) => {
                      const checked = event.currentTarget.checked;
                      setTouched((current) => ({ ...current, [review.approvalStepRunId]: checked }));
                    }}
                  />
                  <Anchor component={Link} size="sm" href={review.childRunPath} aria-label={`Open run of ${label}`}>
                    Open run
                  </Anchor>
                </Group>
                {review.refusal && (
                  <Text id={refusalId} size="xs" c="dimmed">
                    {review.refusal}
                  </Text>
                )}
                {review.preview.map((item, index) => (
                  <Preview key={`${index}-${item.name}`} item={item} label={label} />
                ))}
              </Stack>
            </Paper>
          );
        })}
      </Stack>
    </Stack>
  );
}
