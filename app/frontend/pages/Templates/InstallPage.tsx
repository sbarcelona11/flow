import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  Alert,
  Anchor,
  Badge,
  Button,
  Card,
  Group,
  PasswordInput,
  SegmentedControl,
  Select,
  Stack,
  Switch,
  Table,
  Text,
  Textarea,
  TextInput,
  Title,
} from '@mantine/core';
import { IconAlertTriangle } from '@tabler/icons-react';
import { useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { companyTemplateInstallsPath, newCompanyTemplateInstallPath } from 'shared/routes';
import { PageHeader } from 'shared/ui/PageHeader';

import { KindBadge } from './components/KindBadge';
import { PermissionsSummary, type SecretChoice } from './components/PermissionsSummary';
import {
  type PackageDependency,
  type PackagePermissions,
  templatePath,
  type TemplateDetail,
  type TemplateInput,
} from './types';

interface Pair {
  key: string;
  value: string;
}

interface PlanItem {
  section: string;
  key: string;
  name: string;
  action: 'create' | 'reuse' | 'copy' | 'conflict' | 'error';
  existingId?: number;
  installName?: string;
  package?: string;
}

interface PlanServer {
  key: string;
  name: string;
  transport: string;
  destination: string;
  configItems: { name: string; goesTo: string }[];
}

interface Plan {
  target: 'new_project' | 'existing_project';
  projectName: string;
  digest: string;
  resolved: boolean;
  items: PlanItem[];
  boardAction: string;
  warnings: string[];
  errors?: string[];
  checklist: { kind: string; ref: string }[];
  permissions?: PackagePermissions | null;
  dependencies?: PackageDependency[];
  servers?: PlanServer[];
}

interface Props {
  [key: string]: unknown;
  template: TemplateDetail;
  idempotencyKey: string;
  companyName: string;
  projects: { id: number; name: string }[];
  configItems?: { id: number; name: string }[];
  selection: {
    projectId: number | null;
    projectName: string | null;
    inputs: Pair[];
    resolutions: Pair[];
    secretBindings?: Pair[];
  };
  plan: Plan | null;
  error: string | null;
}

const toRecord = (pairs: Pair[]) => Object.fromEntries(pairs.map((p) => [p.key, p.value]));

/** What the plan is computed with: the kind of each binding, never a typed value. */
const plannedBindings = (choices: Record<string, SecretChoice>) =>
  Object.fromEntries(
    Object.entries(choices)
      .filter(([, choice]) => choice !== '')
      .map(([name, choice]) => [
        name,
        choice.startsWith('item:') ? { config_item_id: choice.slice('item:'.length) } : { value: '' },
      ]),
  );

const ACTION_LABELS: Record<PlanItem['action'], string> = {
  create: 'Create',
  reuse: 'Use existing',
  copy: 'Install as copy',
  conflict: 'Conflict',
  error: 'Can’t install',
};

const itemRef = (item: PlanItem) =>
  item.package ? `${item.section}.${item.package}.${item.key}` : `${item.section}.${item.key}`;

function InputField({
  input,
  value,
  onChange,
}: {
  input: TemplateInput;
  value: string;
  onChange: (v: string) => void;
}) {
  const common = { label: input.label, description: input.description, required: input.required };
  switch (input.type) {
    case 'select':
      return <Select {...common} data={input.options ?? []} value={value} onChange={(v) => onChange(v ?? '')} />;
    case 'boolean':
      return (
        <Switch
          label={input.label}
          description={input.description}
          checked={value === 'true'}
          onChange={(e) => onChange(String(e.currentTarget.checked))}
        />
      );
    case 'text':
      return (
        <Textarea {...common} autosize minRows={2} value={value} onChange={(e) => onChange(e.currentTarget.value)} />
      );
    default:
      return <TextInput {...common} value={value} onChange={(e) => onChange(e.currentTarget.value)} />;
  }
}

const InstallPage = () => {
  const { template, idempotencyKey, companyName, projects, selection, plan, error } = usePage<Props>().props;
  const configItems = usePage<Props>().props.configItems ?? [];
  const permissions = plan?.permissions ?? null;
  const servers = plan?.servers ?? [];
  const reviewable = permissions !== null || servers.length > 0;

  const [inputs, setInputs] = useState<Record<string, string>>(() => ({
    ...Object.fromEntries(template.inputs.map((i) => [i.key, i.default === undefined ? '' : String(i.default)])),
    ...toRecord(selection.inputs),
  }));
  const [secrets, setSecrets] = useState<Record<string, string>>({});
  const [secretValues, setSecretValues] = useState<Record<string, string>>({});
  const [projectName, setProjectName] = useState(selection.projectName ?? '');
  const [submitting, setSubmitting] = useState(false);
  const entered = JSON.stringify({ inputs, secrets, secretValues, projectName });
  const [initiallyEntered] = useState(entered);
  useUnsavedChanges({ dirty: entered !== initiallyEntered, saving: submitting });

  const resolutions = toRecord(selection.resolutions);
  const choices: Record<string, SecretChoice> = toRecord(selection.secretBindings ?? []);
  const intoExisting = selection.projectId !== null;
  const connectorSecrets = new Set(permissions?.secrets.map((s) => s.name) ?? []);
  const promptedSecrets = template.requires.secrets.filter((s) => s.promptAtInstall && !connectorSecrets.has(s.name));

  // The plan depends on where the template goes, how conflicts are resolved and
  // how each connector secret is bound, so those changes re-plan on the server;
  // inputs and secret values stay client-side.
  const replan = (changes: {
    projectId?: number | null;
    resolutions?: Record<string, string>;
    choices?: Record<string, SecretChoice>;
  }) => {
    const projectId = changes.projectId === undefined ? selection.projectId : changes.projectId;
    // Another project has other secrets, so a picked one can't follow.
    const nextChoices =
      changes.projectId === undefined
        ? (changes.choices ?? choices)
        : Object.fromEntries(Object.entries(choices).filter(([, choice]) => !choice.startsWith('item:')));
    router.get(
      newCompanyTemplateInstallPath(),
      {
        namespace: template.namespace,
        slug: template.slug,
        version: template.version,
        ...(template.source === 'company' ? { source: 'company' } : {}),
        ...(projectId ? { project_id: projectId } : {}),
        ...(projectName ? { project_name: projectName } : {}),
        inputs,
        resolutions: changes.resolutions ?? resolutions,
        secret_bindings: plannedBindings(nextChoices),
      },
      { preserveState: true, preserveScroll: true, replace: true },
    );
  };

  const postedBindings = () =>
    Object.fromEntries(
      Object.entries(choices)
        .filter(([, choice]) => choice !== '')
        .map(([name, choice]) => [
          name,
          choice.startsWith('item:')
            ? { config_item_id: choice.slice('item:'.length) }
            : { value: secretValues[name] ?? '' },
        ]),
    );

  const install = (enableNow = false) => {
    if (!plan) return;
    setSubmitting(true);
    router.post(
      companyTemplateInstallsPath(),
      {
        namespace: template.namespace,
        slug: template.slug,
        version: template.version,
        ...(template.source === 'company' ? { source: 'company' } : {}),
        project_id: selection.projectId,
        project_name: projectName,
        inputs,
        secrets,
        resolutions,
        digest: plan.digest,
        idempotency_key: idempotencyKey,
        ...(reviewable ? { enable_now: enableNow } : {}),
        ...(permissions ? { secret_bindings: postedBindings() } : {}),
      },
      { onFinish: () => setSubmitting(false) },
    );
  };

  const shown = plan?.items.filter((item) => item.section !== 'config_items' || item.action !== 'create') ?? [];
  const missingRequired = template.inputs.some((input) => input.required && !(inputs[input.key] ?? '').trim());
  const missingSecretValue = Object.entries(choices).some(
    ([name, choice]) => choice === 'value' && !(secretValues[name] ?? '').trim(),
  );
  const blockedReason = () => {
    if (plan?.errors?.length) return 'This package can’t be installed here';
    if (!plan?.resolved) return 'Resolve the conflicts first';
    if (missingRequired) return 'Fill in the required settings first';
    if (missingSecretValue) return 'Enter every secret value first';
    return null;
  };
  const blocked = blockedReason();

  return (
    <AuthLayout>
      <Head title={`Install ${template.name}`} />
      <Anchor component={Link} href={template.path ?? templatePath(template)} size="sm" c="var(--app-text-tertiary)">
        {template.name}
      </Anchor>
      <PageHeader
        title={`Install ${template.name}`}
        meta={<KindBadge kind={template.kind} />}
        subtitle={`Version ${template.version} · into ${companyName}`}
        mb={24}
      />

      <Stack gap="lg" maw={860}>
        <Card withBorder padding="lg" radius="md">
          <Stack gap="sm">
            <Title order={2} size="h4">
              Where it goes
            </Title>
            {template.kind === 'project' ? (
              <Text size="sm" c="var(--app-text-secondary)">
                A whole-project template always installs as a new project, owned by you.
              </Text>
            ) : (
              <SegmentedControl
                aria-label="Install target"
                value={intoExisting ? 'existing' : 'new'}
                onChange={(value) => replan({ projectId: value === 'new' ? null : (projects[0]?.id ?? null) })}
                data={[
                  { value: 'existing', label: 'An existing project', disabled: projects.length === 0 },
                  { value: 'new', label: 'A new project' },
                ]}
              />
            )}
            {intoExisting ? (
              <Select
                label="Project"
                data={projects.map((p) => ({ value: String(p.id), label: p.name }))}
                value={String(selection.projectId)}
                onChange={(value) => value && replan({ projectId: Number(value) })}
                searchable
              />
            ) : (
              <TextInput
                label="Project name"
                placeholder={plan?.projectName ?? template.name}
                value={projectName}
                onChange={(e) => setProjectName(e.currentTarget.value)}
              />
            )}
          </Stack>
        </Card>

        {(template.inputs.length > 0 || promptedSecrets.length > 0) && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="sm">
              <Title order={2} size="h4">
                Settings
              </Title>
              {template.inputs.map((input) => (
                <InputField
                  key={input.key}
                  input={input}
                  value={inputs[input.key] ?? ''}
                  onChange={(value) => setInputs((prev) => ({ ...prev, [input.key]: value }))}
                />
              ))}
              {promptedSecrets.map((secret) => (
                <PasswordInput
                  key={secret.name}
                  label={secret.name}
                  description={`${(secret.description ?? 'Secret').replace(/\.$/, '')} — optional now, you can add it from the checklist.`}
                  value={secrets[secret.name] ?? ''}
                  onChange={(e) => {
                    const value = e.currentTarget.value;
                    setSecrets((prev) => ({ ...prev, [secret.name]: value }));
                  }}
                  autoComplete="off"
                />
              ))}
            </Stack>
          </Card>
        )}

        {error && (
          <Alert color="red" icon={<IconAlertTriangle size={16} />} title="This template cannot be installed here">
            {error}
          </Alert>
        )}

        {plan && permissions && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="sm">
              <Title order={2} size="h4">
                What this package may do
              </Title>
              <PermissionsSummary
                permissions={permissions}
                dependencies={plan.dependencies ?? []}
                configItems={configItems}
                choices={choices}
                values={secretValues}
                onChoose={(name, choice) => replan({ choices: { ...choices, [name]: choice } })}
                onValue={(name, value) => setSecretValues((prev) => ({ ...prev, [name]: value }))}
              />
            </Stack>
          </Card>
        )}

        {plan && servers.length > 0 && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="sm">
              <Title order={2} size="h4">
                MCP servers it adds
              </Title>
              <Text size="sm" c="var(--app-text-secondary)">
                Each server is called, or launched, with the Config Items listed under it.
              </Text>
              {servers.map((server) => (
                <Stack key={server.key} gap={2}>
                  <Text size="sm" fw={600}>
                    {plainLine(server.name, 120)}
                  </Text>
                  <Text size="sm" ff="monospace">
                    {plainLine(server.destination, 300)}
                  </Text>
                  {server.configItems.map((item) => (
                    <Text key={item.name} size="xs" ff="monospace" c="var(--app-text-secondary)">
                      {`${plainLine(item.name, 120)} → ${plainLine(item.goesTo, 300)}`}
                    </Text>
                  ))}
                </Stack>
              ))}
            </Stack>
          </Card>
        )}

        {plan && (
          <Card withBorder padding="lg" radius="md">
            <Stack gap="sm">
              <Title order={2} size="h4">
                What happens
              </Title>
              {plan.warnings.map((warning) => (
                <Alert key={warning} color="yellow" p="sm">
                  {warning}
                </Alert>
              ))}
              {(plan.errors ?? []).map((problem) => (
                <Alert key={problem} color="red" p="sm">
                  {plainLine(problem, 300)}
                </Alert>
              ))}
              {template.runsThirdPartyImages && (
                <Alert color="yellow" icon={<IconAlertTriangle size={16} />} p="sm">
                  This template runs a third-party container image and third-party prompt text.
                </Alert>
              )}
              <Table verticalSpacing={6}>
                <Table.Thead>
                  <Table.Tr>
                    <Table.Th>Resource</Table.Th>
                    <Table.Th>Result</Table.Th>
                  </Table.Tr>
                </Table.Thead>
                <Table.Tbody>
                  {shown.map((item) => {
                    const ref = itemRef(item);
                    // A package connector can only be installed under another name: using an existing one would send
                    // the package's calls and secrets to a host nobody reviewed for it.
                    const options =
                      item.section === 'api_connectors'
                        ? [{ value: 'copy', label: 'Install as copy' }]
                        : [
                            { value: 'copy', label: 'Install as copy' },
                            { value: 'use_existing', label: 'Use existing' },
                          ];
                    const isConflict = item.action === 'conflict' || resolutions[ref] !== undefined;
                    return (
                      <Table.Tr key={ref}>
                        <Table.Td>
                          <Text size="sm">{plainLine(item.name, 120)}</Text>
                          <Text size="xs" c="var(--app-text-tertiary)">
                            {item.section.replace(/_/g, ' ')}
                          </Text>
                        </Table.Td>
                        <Table.Td>
                          {isConflict ? (
                            <Stack gap={4}>
                              <Text size="xs" c="var(--app-warning-fg)">
                                A different {plainLine(item.name, 120)} already exists in this project.
                              </Text>
                              <SegmentedControl
                                size="xs"
                                aria-label={`Resolve ${item.name}`}
                                value={resolutions[ref] ?? ''}
                                onChange={(value) => replan({ resolutions: { ...resolutions, [ref]: value } })}
                                data={options}
                              />
                              {item.action === 'copy' && item.installName && (
                                <Text size="xs" c="var(--app-text-tertiary)">
                                  Installs as {plainLine(item.installName, 120)}
                                </Text>
                              )}
                            </Stack>
                          ) : (
                            <Badge
                              variant="light"
                              color={item.action === 'create' ? 'green' : item.action === 'error' ? 'red' : 'gray'}
                              tt="none"
                            >
                              {ACTION_LABELS[item.action]}
                              {item.installName && item.installName !== item.name
                                ? ` as ${plainLine(item.installName, 120)}`
                                : ''}
                            </Badge>
                          )}
                        </Table.Td>
                      </Table.Tr>
                    );
                  })}
                </Table.Tbody>
              </Table>
              {plan.checklist.length > 0 && (
                <Text size="sm" c="var(--app-text-secondary)">
                  Afterwards, {plan.checklist.length} {plan.checklist.length === 1 ? 'thing is' : 'things are'} left on
                  the setup checklist. Every trigger starts inactive until you activate it there.
                </Text>
              )}
              {reviewable && (
                <Text size="sm" c="var(--app-text-secondary)">
                  Its connectors, operations, blocks and MCP servers stay disabled until a project writer approves them.
                  Install and enable approves them now, as you, for exactly what is listed above.
                </Text>
              )}
              {reviewable && blocked && (
                <Text size="sm" c="var(--app-warning-fg)">
                  {blocked}
                </Text>
              )}
              <Group justify="flex-end">
                {reviewable ? (
                  <>
                    <Button variant="default" onClick={() => install(false)} loading={submitting} disabled={!!blocked}>
                      Install for review
                    </Button>
                    <Button onClick={() => install(true)} loading={submitting} disabled={!!blocked}>
                      Install and enable
                    </Button>
                  </>
                ) : (
                  <Button onClick={() => install(false)} loading={submitting} disabled={!!blocked}>
                    {blocked ?? 'Install'}
                  </Button>
                )}
              </Group>
            </Stack>
          </Card>
        )}
      </Stack>
    </AuthLayout>
  );
};

export default InstallPage;
