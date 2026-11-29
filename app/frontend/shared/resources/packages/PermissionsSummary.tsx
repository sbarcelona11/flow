import { Alert, Badge, Group, PasswordInput, SegmentedControl, Select, Stack, Text, Title } from '@mantine/core';
import { IconAlertTriangle } from '@tabler/icons-react';

import { unitCostLine } from 'shared/lib/actionCost';
import { type ActionEffect, EFFECT_LABELS } from 'shared/lib/actionEffects';
import { formatCostCents } from 'shared/lib/formatUsage';
import { plainLine } from 'shared/resources/connectors/reviewText';

import { imageLine } from './imageLine';
import { TrustBadge } from './PublisherLabel';
import type { PackageDependency, PackagePermissions, TemplateTrust } from './types';

/** '' = later, from the checklist; 'value' = typed now; 'item:<id>' = an existing secret of the project. */
export type SecretChoice = string;

interface Props {
  permissions: PackagePermissions;
  dependencies: PackageDependency[];
  configItems: { id: number; name: string }[];
  choices: Record<string, SecretChoice>;
  values: Record<string, string>;
  onChoose: (name: string, choice: SecretChoice) => void;
  onValue: (name: string, value: string) => void;
}

const AUTH_LABELS: Record<string, string> = {
  none: 'no sign-in',
  bearer: 'a bearer token',
  api_key_header: 'an API key in a header',
  api_key_query: 'an API key in the address',
  basic: 'a user name and password',
  oauth2: 'OAuth 2.0',
};

const NEEDS_APPROVAL: string[] = ['send', 'irreversible'];

const isEffect = (value: string): value is ActionEffect => value in EFFECT_LABELS;

function trustLine(trust: TemplateTrust | null, publisher: string | null) {
  const who = plainLine(publisher, 80) || 'an unknown publisher';
  if (trust === 'company') return `Your company: published by ${who}, a member of your company.`;
  if (trust === 'verified') return `Verified publisher: ${who}. Reviewed by the catalog maintainers.`;
  return `Community: published by ${who}, reviewed by the catalog maintainers. The publisher is not verified.`;
}

function hostLine(host: PackagePermissions['hosts'][number]) {
  const connector = plainLine(host.connector, 80);
  if (host.authHost) {
    const scopes = host.scopes?.length
      ? `; asks for ${host.scopes.map((scope) => plainLine(scope, 80)).join(', ')}`
      : '';
    return `Signs in to ${plainLine(host.host)} for ${connector}, which is not connected until you connect it${scopes}`;
  }
  if (host.resultHost) return `Fetches results from ${plainLine(host.host)} for ${connector}, without signing in`;
  return `Calls ${plainLine(host.host)} as ${connector}, signing in with ${AUTH_LABELS[host.authType ?? ''] ?? plainLine(host.authType ?? '', 40)}`;
}

function Heading({ children }: { children: string }) {
  return (
    <Title order={3} size="sm">
      {children}
    </Title>
  );
}

function SecretBinding({ secret, props }: { secret: PackagePermissions['secrets'][number]; props: Props }) {
  const choice = props.choices[secret.name] ?? '';
  const target = secret.binding?.installName ?? secret.name;
  const mode = choice.startsWith('item:') ? 'existing' : choice === 'value' ? 'value' : 'later';
  return (
    <Stack
      gap={6}
      p="xs"
      style={{ border: '1px solid var(--app-border-default)', borderRadius: 'var(--mantine-radius-sm)' }}
    >
      <Text fz={13} ff="monospace" style={{ wordBreak: 'break-all' }}>
        {`${plainLine(target, 120)} → ${plainLine(secret.host, 200)}`}
      </Text>
      <SegmentedControl
        size="xs"
        aria-label={`How to set ${secret.name}`}
        value={mode}
        onChange={(next) => {
          if (next === 'value') props.onChoose(secret.name, 'value');
          else if (next === 'later') props.onChoose(secret.name, '');
          else if (props.configItems[0]) props.onChoose(secret.name, `item:${props.configItems[0].id}`);
        }}
        data={[
          { value: 'value', label: 'Enter a value' },
          { value: 'existing', label: 'Use an existing secret', disabled: props.configItems.length === 0 },
          { value: 'later', label: 'Later' },
        ]}
      />
      {mode === 'value' && (
        <PasswordInput
          size="xs"
          label={`Value for ${secret.name}`}
          value={props.values[secret.name] ?? ''}
          onChange={(e) => props.onValue(secret.name, e.currentTarget.value)}
          autoComplete="off"
        />
      )}
      {mode === 'existing' && (
        <Select
          size="xs"
          label={`Secret to send as ${secret.name}`}
          data={props.configItems.map((item) => ({ value: `item:${item.id}`, label: item.name }))}
          value={choice}
          onChange={(value) => value && props.onChoose(secret.name, value)}
          allowDeselect={false}
        />
      )}
      {mode === 'later' && (
        <Text size="xs" c="var(--app-text-tertiary)">
          {`Nothing is sent until you add ${plainLine(target, 120)} from the setup checklist.`}
        </Text>
      )}
    </Stack>
  );
}

/**
 * C10, C14: everything a person approves when installing a package — hosts, which secret goes to which host, what each
 * operation can do, the modules, the dependencies and who stands behind them. Package text is only ever shown through
 * plainLine.
 */
export function PermissionsSummary(props: Props) {
  const { permissions, dependencies } = props;
  const root = permissions.packages.find((row) => !row.dependency);
  const byEffect = new Map<string, PackagePermissions['operations']>();
  for (const operation of permissions.operations) {
    byEffect.set(operation.effect, [...(byEffect.get(operation.effect) ?? []), operation]);
  }
  const newHosts = permissions.hosts.filter((host) => host.newToProject);

  return (
    <Stack gap="md" aria-label="What this package may do" role="region">
      <Group gap="xs">
        <TrustBadge trust={permissions.trust} />
        <Text size="sm">{trustLine(permissions.trust, root?.publisher ?? null)}</Text>
      </Group>
      {permissions.trust === 'community' && newHosts.length > 0 && (
        <Alert color="yellow" icon={<IconAlertTriangle size={16} />} p="sm">
          This package sends data to a host your project has not used before.
        </Alert>
      )}

      <Stack gap={4}>
        <Heading>Hosts it calls</Heading>
        {permissions.hosts.length === 0 && <Text size="sm">None.</Text>}
        {permissions.hosts.map((host) => (
          <Group key={`${host.connector}|${host.host}|${host.resultHost}|${host.authHost}`} gap="xs">
            <Text size="sm">{hostLine(host)}</Text>
            {host.newToProject && (
              <Badge size="sm" variant="light" color="yellow" tt="none">
                New for this project
              </Badge>
            )}
          </Group>
        ))}
      </Stack>

      {permissions.secrets.length > 0 && (
        <Stack gap={6}>
          <Heading>Secrets it sends</Heading>
          {permissions.secrets.map((secret) => (
            <SecretBinding key={`${secret.name}|${secret.host}`} secret={secret} props={props} />
          ))}
        </Stack>
      )}

      {permissions.operations.length > 0 && (
        <Stack gap={6}>
          <Heading>What it can do</Heading>
          {[...byEffect.entries()].map(([effect, operations]) => (
            <Stack key={effect} gap={2}>
              <Text size="sm" fw={600}>
                {isEffect(effect) ? EFFECT_LABELS[effect] : plainLine(effect, 40)}
                {NEEDS_APPROVAL.includes(effect) ? ' — needs an approval step before it runs' : ''}
              </Text>
              {operations.map((operation) => (
                <div key={`${operation.package}|${operation.connector}|${operation.label}`}>
                  <Text size="sm" ff="monospace">
                    {`${plainLine(operation.label)} · ${plainLine(operation.connector, 80)}${
                      operation.costCents ? ` · ${formatCostCents(operation.costCents)} per call` : ''
                    }`}
                  </Text>
                  {unitCostLine(operation) && (
                    <Text size="xs" c="dimmed">
                      {plainLine(unitCostLine(operation) ?? '', 160)}
                    </Text>
                  )}
                  {operation.responseFile && (
                    <Text size="xs" c="dimmed">
                      {imageLine(operation.responseFile)}
                    </Text>
                  )}
                </div>
              ))}
            </Stack>
          ))}
        </Stack>
      )}

      {permissions.modules.length > 0 && (
        <Stack gap={4}>
          <Heading>Blocks and types it adds</Heading>
          {permissions.modules.map((module) => (
            <Text key={module.ref} size="sm">
              {`${plainLine(module.label, 120)} — ${module.composite ? 'composite block' : module.kind} ${plainLine(module.ref, 120)}`}
            </Text>
          ))}
        </Stack>
      )}

      {dependencies.length > 0 && (
        <Stack gap={4}>
          <Heading>Packages it needs</Heading>
          {dependencies.map((dependency) => (
            <Group key={dependency.ref} gap="xs">
              <Text size="sm" ff="monospace">
                {`${plainLine(dependency.ref, 120)} · ${dependency.digest.slice(0, 12)}`}
              </Text>
              <TrustBadge trust={dependency.trust} />
              <Text size="xs" c="var(--app-text-tertiary)">
                {dependency.action === 'reuse' ? 'Already in this project' : 'Installed with it, waiting for review'}
              </Text>
            </Group>
          ))}
        </Stack>
      )}
    </Stack>
  );
}
