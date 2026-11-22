import { Head, router, usePage } from '@inertiajs/react';
import { Alert, Anchor, Badge, Button, Card, Checkbox, Group, List, Stack, Text, Title } from '@mantine/core';
import { useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { type ActionEffect, EFFECT_LABELS } from 'shared/lib/actionEffects';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { PageHeader } from 'shared/ui/PageHeader';

interface PortChange {
  kind: string;
  name: string | null;
  from: string | null;
  to: string | null;
  breaking: boolean;
}

interface OperationRow {
  name: string;
  action: 'keep' | 'change' | 'add' | 'remove';
  label: string;
  effectFrom?: string | null;
  effectTo?: string | null;
  changes: string[];
}

interface ConnectorRow {
  key: string;
  name: string;
  action: 'keep' | 'update' | 'create' | 'remove';
  hostFrom: string | null;
  hostTo: string | null;
  changes: string[];
  operations: OperationRow[];
}

interface SecretRow {
  id: string;
  connector: string;
  name: string;
  item: string;
  fallback?: string | null;
  hostFrom: string | null;
  hostTo: string;
  status: 'kept' | 'confirm' | 'new';
}

interface ModuleRow {
  ref: string;
  kind: string;
  label: string;
  action: 'create' | 'carry';
  previous?: string | null;
  diff?: { changes: PortChange[]; breaking: boolean } | null;
}

interface AffectedStep {
  workflowId: number;
  workflow: string;
  stepId: number;
  step: string;
  from: string;
  to: string;
  breaking: boolean;
}

export interface UpgradePlan {
  from: string | null;
  to: string;
  version: number;
  digest: string;
  blockers: string[];
  callouts: { kind: string; message: string }[];
  affectedSteps: AffectedStep[];
  connectors: ConnectorRow[];
  secrets: SecretRow[];
  modules: ModuleRow[];
}

interface Props {
  [key: string]: unknown;
  install: { id: number; name: string; ref: string | null; version: number };
  plan: UpgradePlan;
  error: string | null;
  paths: { install: string; apply: string };
}

const effectLabel = (effect: string | null | undefined) =>
  effect ? (EFFECT_LABELS[effect as ActionEffect] ?? plainLine(effect, 20)) : '';

const portName = (change: PortChange) => plainLine(change.name, 64);
const typeName = (ref: string | null) => plainLine(ref, 120);

/** One port diff change in words. */
function describeChange(change: PortChange): string {
  switch (change.kind) {
    case 'in_added':
      return `Input ${portName(change)} is added`;
    case 'in_removed':
      return `Input ${portName(change)} was removed`;
    case 'in_retyped':
      return `Input ${portName(change)} now takes ${typeName(change.to)} instead of ${typeName(change.from)}`;
    case 'out_added':
      return `Output ${portName(change)} is added`;
    case 'out_removed':
      return `Output ${portName(change)} was removed`;
    case 'out_retyped':
      return `Output ${portName(change)} is now ${typeName(change.to)} instead of ${typeName(change.from)}`;
    case 'setting_added':
      return `Setting ${portName(change)} is added${change.breaking ? ' and required' : ''}`;
    case 'setting_removed':
      return `Setting ${portName(change)} was removed`;
    case 'setting_now_required':
      return `Setting ${portName(change)} is now required`;
    case 'effect_raised':
      return `Its effect is raised from ${effectLabel(change.from) || 'none'} to ${effectLabel(change.to)}`;
    case 'uses_changed':
      return `It calls ${plainLine(change.to, 120)} instead of ${plainLine(change.from, 120)}`;
    case 'executor_changed':
      return `It runs as ${plainLine(change.to, 20)} instead of ${plainLine(change.from, 20)}`;
    default:
      return plainLine(change.kind, 40);
  }
}

const ACTION_TEXT: Record<ConnectorRow['action'], string> = {
  keep: 'Unchanged',
  update: 'Updated in place',
  create: 'Added',
  remove: 'Turned off',
};

function ConnectorCard({ row }: { row: ConnectorRow }) {
  const operations = row.operations.filter((operation) => operation.action !== 'keep');
  return (
    <Stack gap={6}>
      <Group gap="xs">
        <Text size="sm" fw={600}>
          {plainLine(row.name, 80)}
        </Text>
        <Badge variant="light" color={row.action === 'keep' ? 'gray' : 'blue'} tt="none">
          {ACTION_TEXT[row.action]}
        </Badge>
      </Group>
      {row.changes.length > 0 && (
        <List size="sm" spacing={2}>
          {row.changes.map((change) => (
            <List.Item key={change}>{plainLine(change, 300)}</List.Item>
          ))}
        </List>
      )}
      {operations.map((operation) => (
        <Stack key={`${operation.action}:${operation.name}`} gap={2} pl="md">
          <Text size="sm" ff="monospace">
            {`${plainLine(operation.label, 160)} · ${plainLine(operation.name, 80)}`}
          </Text>
          <Text size="xs" c="var(--app-text-secondary)">
            {[
              ...operation.changes.map((change) => plainLine(change, 300)),
              operation.effectTo ? `Effect: ${effectLabel(operation.effectTo)}` : '',
            ]
              .filter(Boolean)
              .join(' · ')}
          </Text>
        </Stack>
      ))}
    </Stack>
  );
}

function SecretChoice({
  secret,
  checked,
  onChange,
}: {
  secret: SecretRow;
  checked: boolean;
  onChange: (value: boolean) => void;
}) {
  const pair = `${plainLine(secret.item, 80)} → ${plainLine(secret.hostTo, 120)}`;
  if (secret.status === 'confirm') {
    return (
      <Checkbox
        checked={checked}
        onChange={(event) => onChange(event.currentTarget.checked)}
        label={`Send ${pair}`}
        description={`It goes to ${plainLine(secret.hostFrom, 120)} today. Left unticked, ${plainLine(
          secret.fallback,
          80,
        )} is used instead and stays empty until you add a value.`}
      />
    );
  }
  return (
    <Text size="sm" ff="monospace">
      {secret.status === 'new' ? `${pair} (new, empty until you add a value)` : pair}
    </Text>
  );
}

const UpgradePage = () => {
  const { install, plan, error, paths } = usePage<Props>().props;
  const [confirmed, setConfirmed] = useState<string[]>([]);
  const [acknowledged, setAcknowledged] = useState(false);
  const [applying, setApplying] = useState(false);
  const blocked = plan.blockers.length > 0;
  const needsAcknowledgement = plan.callouts.length > 0;

  const toggleSecret = (id: string, value: boolean) =>
    setConfirmed((current) => (value ? [...current, id] : current.filter((entry) => entry !== id)));

  const apply = () => {
    setApplying(true);
    router.post(
      paths.apply,
      {
        version: plan.version,
        digest: plan.digest,
        acknowledged: acknowledged ? '1' : '0',
        confirmed_secrets: confirmed,
      },
      { preserveScroll: true, onFinish: () => setApplying(false) },
    );
  };

  return (
    <AuthLayout>
      <Head title={`Upgrade ${install.name}`} />
      <PageHeader
        title={`Upgrade ${plainLine(install.name, 80)} to version ${plan.version}`}
        subtitle={`From ${plainLine(plan.from, 120)} to ${plainLine(plan.to, 120)}. Nothing changes until you apply it, and no step moves on its own.`}
        mb={20}
      />
      <Stack gap="lg" maw={860}>
        {error && (
          <Alert color="red" variant="light" role="alert">
            {plainLine(error, 400)}
          </Alert>
        )}
        {blocked && (
          <Alert color="red" variant="light" title="This upgrade can't be applied yet">
            <List size="sm" spacing={2}>
              {plan.blockers.map((blocker) => (
                <List.Item key={blocker}>{plainLine(blocker, 400)}</List.Item>
              ))}
            </List>
          </Alert>
        )}
        {needsAcknowledgement && (
          <Alert color="orange" variant="light" title="Look at these before you apply">
            <List size="sm" spacing={2}>
              {plan.callouts.map((callout) => (
                <List.Item key={`${callout.kind}:${callout.message}`}>{plainLine(callout.message, 400)}</List.Item>
              ))}
            </List>
          </Alert>
        )}
        {plan.connectors.length > 0 && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="md">
              <Title order={2} size="h4">
                Connectors
              </Title>
              {plan.connectors.map((row) => (
                <ConnectorCard key={row.key} row={row} />
              ))}
            </Stack>
          </Card>
        )}
        {plan.secrets.length > 0 && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="sm">
              <Title order={2} size="h4">
                Secrets and where they go
              </Title>
              {plan.secrets.map((secret) => (
                <SecretChoice
                  key={secret.id}
                  secret={secret}
                  checked={confirmed.includes(secret.id)}
                  onChange={(value) => toggleSecret(secret.id, value)}
                />
              ))}
            </Stack>
          </Card>
        )}
        {plan.modules.length > 0 && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="sm">
              <Title order={2} size="h4">
                Blocks and types
              </Title>
              {plan.modules.map((row) => (
                <Stack key={row.ref} gap={2}>
                  <Text size="sm" fw={600}>
                    {`${plainLine(row.label, 120)} — ${plainLine(row.ref, 120)}${
                      row.action === 'carry' ? ' (already here, kept)' : ' (added next to the old version)'
                    }`}
                  </Text>
                  {row.previous && row.diff && (
                    <Text size="xs" c={row.diff.breaking ? 'var(--app-warning-fg)' : 'var(--app-text-secondary)'}>
                      {row.diff.changes.length === 0
                        ? `Same inputs, outputs and settings as ${plainLine(row.previous, 120)}.`
                        : `Compared with ${plainLine(row.previous, 120)}: ${row.diff.changes.map(describeChange).join('; ')}.`}
                    </Text>
                  )}
                </Stack>
              ))}
            </Stack>
          </Card>
        )}
        {plan.affectedSteps.length > 0 && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="xs">
              <Title order={2} size="h4">
                Steps that stay on the old version
              </Title>
              <Text size="sm" c="var(--app-text-secondary)">
                They keep running as they are. Move them from the workflow builder when you are ready.
              </Text>
              {plan.affectedSteps.map((step) => (
                <Text key={step.stepId} size="sm">
                  {`${plainLine(step.workflow, 80)} / ${plainLine(step.step, 80)}: ${plainLine(step.from, 120)}${
                    step.breaking ? ' (the new version may not fit)' : ''
                  }`}
                </Text>
              ))}
            </Stack>
          </Card>
        )}
        {needsAcknowledgement && !blocked && (
          <Checkbox
            checked={acknowledged}
            onChange={(event) => setAcknowledged(event.currentTarget.checked)}
            label="I have looked at the changes called out above"
          />
        )}
        <Group justify="space-between">
          <Anchor href={paths.install} size="sm">
            Back to the install
          </Anchor>
          <Button onClick={apply} loading={applying} disabled={blocked || (needsAcknowledgement && !acknowledged)}>
            Apply the upgrade
          </Button>
        </Group>
      </Stack>
    </AuthLayout>
  );
};

export default UpgradePage;
