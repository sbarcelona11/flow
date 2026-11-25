import { Alert, Anchor, Button, Group, Paper, Stack, Text, Textarea } from '@mantine/core';
import { useState } from 'react';

import type StepRun from 'types/generated/StepRun';

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;

function expiryLabel(step: StepRun, now: number): string | null {
  const { timeoutSeconds } = step.stepKindConfig;
  if (!step.startedAt || timeoutSeconds === undefined) return null;
  const left = new Date(step.startedAt).getTime() + timeoutSeconds * 1000 - now;
  if (left <= 0) return 'Expiring…';
  if (left < HOUR) return `Expires in ${Math.max(1, Math.ceil(left / MINUTE))} min`;
  if (left < 48 * HOUR) return `Expires in ${Math.ceil(left / HOUR)} h`;
  return `Expires in ${Math.ceil(left / (24 * HOUR))} days`;
}

export interface EditableAsset {
  stepRunId: number;
  id: number;
  name: string;
  content: string;
  editedBy?: string | null;
  editedAt?: string | null;
  originalUrl?: string | null;
}

interface EditHandlers {
  onSuccess: () => void;
  onError: (errors: Record<string, string>) => void;
  onFinish: () => void;
}

function EditableOutput({
  asset,
  locked,
  onSave,
}: {
  asset: EditableAsset;
  locked: boolean;
  onSave: (assetId: number, content: string, handlers: EditHandlers) => void;
}) {
  const [editing, setEditing] = useState(false);
  const [content, setContent] = useState(asset.content);
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const save = () => {
    setError(null);
    setSaving(true);
    onSave(asset.id, content, {
      onSuccess: () => setEditing(false),
      onError: (errors) => setError(Object.values(errors)[0] ?? 'Could not save the edit.'),
      onFinish: () => setSaving(false),
    });
  };

  return (
    <Stack gap="xs">
      <Group justify="space-between">
        <Text size="sm" fw={500}>
          {asset.name}
        </Text>
        {!editing && (
          <Button
            size="compact-sm"
            variant="default"
            aria-label={`Edit ${asset.name}`}
            disabled={locked}
            onClick={() => {
              setContent(asset.content);
              setEditing(true);
            }}
          >
            Edit
          </Button>
        )}
      </Group>
      {asset.editedBy && (
        <Text size="xs" c="dimmed">
          Edited by {asset.editedBy}
          {asset.editedAt ? ` at ${new Date(asset.editedAt).toLocaleString()}` : ''}
          {asset.originalUrl && (
            <>
              {' · '}
              <Anchor size="xs" href={asset.originalUrl}>
                Original version
              </Anchor>
            </>
          )}
        </Text>
      )}
      {editing && (
        <>
          <Textarea
            aria-label={asset.name}
            value={content}
            onChange={(e) => setContent(e.currentTarget.value)}
            disabled={locked}
            autosize
            minRows={4}
          />
          {error && (
            <Alert color="red" role="alert" p="xs">
              {error}
            </Alert>
          )}
          <Group>
            <Button size="compact-sm" disabled={locked || saving} onClick={save}>
              Save
            </Button>
            <Button size="compact-sm" variant="subtle" disabled={locked} onClick={() => setEditing(false)}>
              Cancel
            </Button>
          </Group>
        </>
      )}
    </Stack>
  );
}

interface ApprovalPanelProps {
  step: StepRun;
  now: number;
  canControl: boolean;
  notYoursNote: string;
  loading: boolean;
  onDecide: (decision: 'approve' | 'reject', note: string) => void;
  editableAssets?: EditableAsset[];
  onSaveEdit?: (assetId: number, content: string, handlers: EditHandlers) => void;
}

export function ApprovalPanel({
  step,
  now,
  canControl,
  notYoursNote,
  loading,
  onDecide,
  editableAssets = [],
  onSaveEdit,
}: ApprovalPanelProps) {
  const [note, setNote] = useState('');
  const expiry = expiryLabel(step, now);

  return (
    <Paper component="section" aria-label="Approval needed" withBorder p="md" radius={0}>
      <Stack gap="sm">
        <Group justify="space-between">
          <Text fw={600}>Approval needed</Text>
          {expiry && (
            <Text size="xs" c="dimmed">
              {expiry}
            </Text>
          )}
        </Group>
        <Text size="sm" c="dimmed">
          {step.stepName}
        </Text>
        {step.stepInstructions && <Text size="sm">{step.stepInstructions}</Text>}
        {!canControl && (
          <Text size="sm" c="dimmed">
            {notYoursNote}
          </Text>
        )}
        {canControl && step.stepKindConfig.allowEdit && onSaveEdit && editableAssets.length > 0 && (
          <Stack gap="sm">
            {editableAssets.map((asset) => (
              <EditableOutput key={asset.name} asset={asset} locked={loading} onSave={onSaveEdit} />
            ))}
          </Stack>
        )}
        {canControl && (
          <>
            <Textarea
              id="approval-note"
              label="Note (optional)"
              value={note}
              onChange={(e) => setNote(e.currentTarget.value)}
              autosize
              minRows={2}
            />
            <Group>
              <Button loading={loading} onClick={() => onDecide('approve', note)}>
                Approve
              </Button>
              <Button variant="light" color="red" loading={loading} onClick={() => onDecide('reject', note)}>
                Reject
              </Button>
            </Group>
          </>
        )}
      </Stack>
    </Paper>
  );
}
