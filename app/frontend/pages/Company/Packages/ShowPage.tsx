import { Head, Link, router, usePage } from '@inertiajs/react';
import { Alert, Anchor, Badge, Button, Card, Group, Stack, Table, Text, Textarea, Title } from '@mantine/core';
import { modals } from '@mantine/modals';
import { IconAlertTriangle } from '@tabler/icons-react';

import { AuthLayout } from 'layouts/AuthLayout';

import { type ActionEffect, EFFECT_LABELS } from 'shared/lib/actionEffects';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { revokeVersionCompanyCompanyPackagePath, withdrawVersionCompanyCompanyPackagePath } from 'shared/routes';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';

interface PackageDetail {
  identifier: string;
  name: string;
  summary: string | null;
  kind: string;
  version: number;
  publishedBy: string | null;
  contents: {
    workflows: { name: string }[];
    apiConnectors: { name: string; host: string; operations: { label: string; effect: string }[] }[];
    modules: { ref: string; kind: string; label: string }[];
  };
  requires: { secrets: { name: string }[] };
  dependencies: { ref: string; digest: string; source?: 'company' }[];
}

interface PackageVersionRow {
  version: number;
  ref: string;
  digest: string;
  publishedAt: string;
  publishedBy: string | null;
  state: 'active' | 'withdrawn' | 'revoked';
  reason: string | null;
  installCount: number;
  installPath: string | null;
  canManage: boolean;
}

interface Props {
  [key: string]: unknown;
  package: PackageDetail;
  installPath: string | null;
  versions: PackageVersionRow[];
}

const STATE_LABEL = { active: 'Available', withdrawn: 'Withdrawn', revoked: 'Revoked' } as const;
const STATE_COLOR = { active: 'green', withdrawn: 'gray', revoked: 'red' } as const;

const effectLabel = (effect: string) =>
  effect in EFFECT_LABELS ? EFFECT_LABELS[effect as ActionEffect] : plainLine(effect, 40);

function ReasonForm({ onChange }: { onChange: (reason: string) => void }) {
  return (
    <Textarea
      label="Reason"
      description="Shown to everyone who installed this version."
      autosize
      minRows={2}
      data-autofocus
      onChange={(event) => onChange(event.currentTarget.value)}
    />
  );
}

const ShowPage = () => {
  const { package: pkg, installPath, versions } = usePage<Props>().props;
  const slug = pkg.identifier.split('/')[1];

  const takeOut = (row: PackageVersionRow, kind: 'withdraw' | 'revoke') => {
    let reason = '';
    modals.openConfirmModal({
      title: kind === 'revoke' ? `Revoke version ${row.version}` : `Withdraw version ${row.version}`,
      children: (
        <Stack gap="sm">
          <Text size="sm">
            {kind === 'revoke'
              ? 'Everything installed from this version is disabled and new runs that use it are refused. Use this when it is unsafe.'
              : 'Nobody can install this version any more. What is already installed keeps working.'}
          </Text>
          <ReasonForm onChange={(value) => (reason = value)} />
        </Stack>
      ),
      labels: { confirm: kind === 'revoke' ? 'Revoke' : 'Withdraw', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => {
        const path =
          kind === 'revoke'
            ? revokeVersionCompanyCompanyPackagePath(slug, row.version)
            : withdrawVersionCompanyCompanyPackagePath(slug, row.version);
        router.post(path, { reason });
      },
    });
  };

  return (
    <AuthLayout>
      <Head title={`${pkg.name} — Your company`} />
      <Anchor component={Link} href="/templates?tab=company" size="sm" c="var(--app-text-tertiary)">
        Your company&apos;s packages
      </Anchor>
      <PageHeader
        title={pkg.name}
        subtitle={pkg.summary ?? undefined}
        meta={
          <Group gap="xs">
            <Badge size="sm" variant="light" color="blue" tt="none">
              Your company
            </Badge>
            <Text size="xs" ff="var(--app-font-mono)" c="var(--app-text-tertiary)">
              {pkg.identifier}
            </Text>
          </Group>
        }
        actions={
          installPath && (
            <Button component="a" href={installPath}>
              Install
            </Button>
          )
        }
        mb={24}
      />

      <Stack gap="lg" maw={900}>
        {!installPath && (
          <Alert color="red" icon={<IconAlertTriangle size={16} />} title="No version can be installed">
            Every version was withdrawn or revoked. Publish a new version from the project it came from.
          </Alert>
        )}
        <Card withBorder padding="lg" radius="md">
          <Stack gap="sm">
            <Title order={2} size="h4">
              What it contains
            </Title>
            {pkg.contents.apiConnectors.map((connector) => (
              <Stack key={connector.name} gap={2}>
                <Text size="sm" fw={600}>{`${plainLine(connector.name, 80)}: calls ${plainLine(connector.host)}`}</Text>
                {connector.operations.map((operation) => (
                  <Text key={operation.label} size="sm" ff="var(--app-font-mono)">
                    {`${plainLine(operation.label)} · ${effectLabel(operation.effect)}`}
                  </Text>
                ))}
              </Stack>
            ))}
            {pkg.contents.modules.length > 0 && (
              <Text size="sm">
                {`Blocks and types: ${pkg.contents.modules.map((module) => plainLine(module.label, 60)).join(', ')}`}
              </Text>
            )}
            {pkg.contents.workflows.length > 0 && (
              <Text size="sm">{`Workflows: ${pkg.contents.workflows.map((w) => plainLine(w.name, 60)).join(', ')}`}</Text>
            )}
            {pkg.requires.secrets.length > 0 && (
              <Text size="sm">{`Secrets it names: ${pkg.requires.secrets.map((s) => s.name).join(', ')}. Their values never leave the project that published it.`}</Text>
            )}
            {pkg.dependencies.length > 0 && (
              <Text size="sm">{`Packages it needs: ${pkg.dependencies.map((d) => plainLine(d.ref, 120)).join(', ')}`}</Text>
            )}
            <Text size="xs" c="var(--app-text-tertiary)">
              Installing shows exactly what it calls and asks for approval first. Everything it installs waits for a
              project writer to approve it.
            </Text>
          </Stack>
        </Card>

        <Card withBorder padding="lg" radius="md">
          <Stack gap="sm">
            <Title order={2} size="h4">
              Versions
            </Title>
            <ResourceTableShell>
              <Table layout="fixed">
                <Table.Thead>
                  <Table.Tr>
                    <ResourceTh w={90}>Version</ResourceTh>
                    <ResourceTh>Published</ResourceTh>
                    <ResourceTh w={120}>Status</ResourceTh>
                    <ResourceTh align="right" w={250}>
                      Actions
                    </ResourceTh>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {versions.map((row) => (
                    <Table.Tr key={row.version}>
                      <Table.Td>{`v${row.version}`}</Table.Td>
                      <Table.Td>
                        <Text size="sm">
                          {new Date(row.publishedAt).toLocaleDateString()}
                          {row.publishedBy ? ` by ${plainLine(row.publishedBy, 80)}` : ''}
                        </Text>
                        <Text size="xs" ff="var(--app-font-mono)" c="var(--app-text-tertiary)">
                          {`${row.digest.slice(0, 12)} · ${row.installCount} installs`}
                        </Text>
                        {row.reason && (
                          <Text size="xs" c="var(--app-text-secondary)">
                            {plainLine(row.reason, 200)}
                          </Text>
                        )}
                      </Table.Td>
                      <Table.Td>
                        <Badge variant="light" color={STATE_COLOR[row.state]} tt="none">
                          {STATE_LABEL[row.state]}
                        </Badge>
                      </Table.Td>
                      <Table.Td>
                        <Group gap={6} justify="flex-end">
                          {row.installPath && (
                            <Button
                              component="a"
                              href={row.installPath}
                              size="compact-xs"
                              variant="light"
                              aria-label={`Install version ${row.version}`}
                            >
                              Install
                            </Button>
                          )}
                          {row.canManage && row.state === 'active' && (
                            <Button
                              size="compact-xs"
                              variant="default"
                              aria-label={`Withdraw version ${row.version}`}
                              onClick={() => takeOut(row, 'withdraw')}
                            >
                              Withdraw
                            </Button>
                          )}
                          {row.canManage && (
                            <Button
                              size="compact-xs"
                              variant="subtle"
                              color="red"
                              aria-label={`Revoke version ${row.version}`}
                              onClick={() => takeOut(row, 'revoke')}
                            >
                              Revoke
                            </Button>
                          )}
                        </Group>
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </ResourceTableShell>
          </Stack>
        </Card>
      </Stack>
    </AuthLayout>
  );
};

export default ShowPage;
