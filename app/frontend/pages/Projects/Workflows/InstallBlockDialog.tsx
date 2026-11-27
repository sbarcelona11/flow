import { Alert, Anchor, Badge, Button, Group, Loader, Modal, Stack, Table, Text } from '@mantine/core';
import { IconAlertTriangle } from '@tabler/icons-react';
import { useCallback, useEffect, useRef, useState } from 'react';

import type { CompanyBlock, ModuleBlock } from '@/types/generated';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { plainLine } from 'shared/resources/connectors/reviewText';
import { plannedBindings, postedBindings } from 'shared/resources/packages/installBindings';
import { PermissionsSummary, type SecretChoice } from 'shared/resources/packages/PermissionsSummary';
import type { InstallPlan } from 'shared/resources/packages/types';
import { companyTemplateInstallsPath, newCompanyTemplateInstallPath } from 'shared/routes';

const JSON_BODY = { 'Content-Type': 'application/json' };

interface PlanResponse {
  template: {
    inputs: { required?: boolean }[];
    requires: { secrets: { name: string; promptAtInstall?: boolean }[] };
  };
  idempotencyKey: string;
  configItems?: { id: number; name: string }[];
  plan: InstallPlan | null;
  error: string | null;
}

interface Created {
  installId: number;
  setupPath: string;
  pendingItems: number;
}

interface Props {
  projectId: number;
  entry: CompanyBlock;
  /** Fetches the project's blocks again; resolves with the fresh list. */
  reloadBlocks: () => Promise<ModuleBlock[]>;
  /** Adds the block once it is installed, enabled and its setup is complete. */
  onInsert: (block: ModuleBlock) => void;
  onClose: () => void;
}

const ACTION_LABELS: Record<InstallPlan['items'][number]['action'], string> = {
  create: 'Create',
  reuse: 'Use existing',
  copy: 'Install as copy',
  conflict: 'Conflict',
  error: 'Can’t install',
};

const RELOAD_TIMEOUT_MS = 15000;

const withTimeout = <T,>(promise: Promise<T>, ms: number): Promise<T> =>
  new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('timeout')), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (error: unknown) => {
        clearTimeout(timer);
        reject(error instanceof Error ? error : new Error('failed'));
      },
    );
  });

const FINISH_MESSAGE = 'Installed. Finish the setup before adding it.';

export function InstallBlockDialog({ projectId, entry, reloadBlocks, onInsert, onClose }: Props) {
  const { namespace, slug, version } = entry.package;
  const [loaded, setLoaded] = useState<PlanResponse | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [planning, setPlanning] = useState(true);
  const [choices, setChoices] = useState<Record<string, SecretChoice>>({});
  const [values, setValues] = useState<Record<string, string>>({});
  const [submitting, setSubmitting] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const [setupPath, setSetupPath] = useState<string | null>(null);
  const [reloadFailed, setReloadFailed] = useState(false);
  const latestPlan = useRef(0);

  const installPageHref = newCompanyTemplateInstallPath({
    namespace,
    slug,
    version,
    source: 'company',
    project_id: projectId,
  });
  const bindingsKey = JSON.stringify(plannedBindings(choices));

  useEffect(() => {
    const turn = ++latestPlan.current;
    setPlanning(true);
    const path = newCompanyTemplateInstallPath({
      namespace,
      slug,
      version,
      source: 'company',
      project_id: projectId,
      secret_bindings: JSON.parse(bindingsKey) as object,
    });
    apiRequest<PlanResponse>(path, { headers: JSON_BODY })
      .then((body) => {
        if (turn !== latestPlan.current) return;
        setLoaded(body);
        setLoadError(null);
      })
      .catch((error: unknown) => {
        if (turn !== latestPlan.current) return;
        setLoadError(error instanceof ApiError ? error.message : 'The install plan could not be loaded.');
      })
      .finally(() => {
        if (turn === latestPlan.current) setPlanning(false);
      });
  }, [namespace, slug, version, projectId, bindingsKey]);

  const plan = loaded?.plan ?? null;
  const permissions = plan?.permissions ?? null;
  const reviewable = permissions !== null || (plan?.servers?.length ?? 0) > 0;

  const needsInstallPage = (): string | null => {
    if (!loaded || !plan) return null;
    if (plan.errors?.length) return 'This package can’t be installed from here.';
    if (!plan.resolved)
      return 'Some of what it installs conflicts with what the project has. Resolve that on the install page.';
    if (loaded.template.inputs.some((input) => input.required))
      return 'This package asks for settings, which the install page collects.';
    const connectorSecrets = new Set(permissions?.secrets.map((secret) => secret.name) ?? []);
    if (
      loaded.template.requires.secrets.some((secret) => secret.promptAtInstall && !connectorSecrets.has(secret.name))
    ) {
      return 'This package asks for a secret while installing, which the install page collects.';
    }
    return null;
  };
  const redirectReason = needsInstallPage();
  const missingSecretValue = Object.entries(choices).some(
    ([name, choice]) => choice === 'value' && !(values[name] ?? '').trim(),
  );

  const install = useCallback(async () => {
    if (!loaded || !plan || submitting) return;
    setSubmitting(true);
    setProblem(null);
    try {
      const created = await apiRequest<Created>(companyTemplateInstallsPath(), {
        method: 'POST',
        headers: JSON_BODY,
        body: JSON.stringify({
          namespace,
          slug,
          version,
          source: 'company',
          project_id: projectId,
          digest: plan.digest,
          idempotency_key: loaded.idempotencyKey,
          ...(reviewable ? { enable_now: true } : {}),
          ...(permissions ? { secret_bindings: postedBindings(choices, values) } : {}),
        }),
      });
      if (created.pendingItems > 0) {
        setSetupPath(created.setupPath);
        return;
      }
      let fresh: ModuleBlock[];
      try {
        fresh = await withTimeout(reloadBlocks(), RELOAD_TIMEOUT_MS);
      } catch {
        setSetupPath(created.setupPath);
        setReloadFailed(true);
        return;
      }
      const block = fresh.find((candidate) => candidate.key === entry.key && candidate.available);
      if (!block) {
        setSetupPath(created.setupPath);
        return;
      }
      onInsert(block);
      onClose();
    } catch (error) {
      if (error instanceof ApiError && error.status === 409) {
        const changed = error.body as Partial<PlanResponse> | null;
        if (changed?.plan) setLoaded({ ...(changed as PlanResponse), error: null });
      }
      setProblem(error instanceof ApiError ? error.message : 'The install failed, so nothing was added.');
    } finally {
      setSubmitting(false);
    }
  }, [
    loaded,
    plan,
    submitting,
    namespace,
    slug,
    version,
    projectId,
    reviewable,
    permissions,
    choices,
    values,
    reloadBlocks,
    entry.key,
    onInsert,
    onClose,
  ]);

  const shown = plan?.items.filter((item) => item.section !== 'config_items' || item.action !== 'create') ?? [];

  const body = () => {
    if (setupPath) {
      return (
        <Stack gap="sm">
          <Text size="sm">
            {reloadFailed
              ? 'Installed, but the block list could not be reloaded. Close this and open the Blocks panel again to add it.'
              : FINISH_MESSAGE}
          </Text>
          <Anchor href={setupPath} target="_blank" rel="noopener noreferrer" size="sm">
            Finish the setup
          </Anchor>
          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Close
            </Button>
          </Group>
        </Stack>
      );
    }
    if (!loaded) {
      return loadError ? (
        <Alert color="red" icon={<IconAlertTriangle size={16} />}>
          {loadError}
        </Alert>
      ) : (
        <Loader size="sm" role="status" aria-label="Loading the install plan" />
      );
    }
    return (
      <Stack gap="md">
        <Text size="sm" c="var(--app-text-secondary)">
          {plainLine(entry.package.ref, 160)}
        </Text>
        {loaded.error && (
          <Alert color="red" icon={<IconAlertTriangle size={16} />}>
            {plainLine(loaded.error, 300)}
          </Alert>
        )}
        {plan && (
          <>
            {plan.warnings.map((warning) => (
              <Alert key={warning} color="yellow" p="sm">
                {warning}
              </Alert>
            ))}
            {(plan.errors ?? []).map((message) => (
              <Alert key={message} color="red" p="sm">
                {plainLine(message, 300)}
              </Alert>
            ))}
            <Table verticalSpacing={6}>
              <Table.Tbody>
                {shown.map((item) => (
                  <Table.Tr key={`${item.section}.${item.package ?? ''}.${item.key}`}>
                    <Table.Td>
                      <Text size="sm">{plainLine(item.name, 120)}</Text>
                      <Text size="xs" c="var(--app-text-tertiary)">
                        {item.section.replace(/_/g, ' ')}
                      </Text>
                    </Table.Td>
                    <Table.Td>
                      <Badge variant="light" color={item.action === 'create' ? 'green' : 'gray'} tt="none">
                        {ACTION_LABELS[item.action]}
                      </Badge>
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
            {permissions && (
              <PermissionsSummary
                permissions={permissions}
                dependencies={plan.dependencies ?? []}
                configItems={loaded.configItems ?? []}
                choices={choices}
                values={values}
                onChoose={(name, choice) => setChoices((was) => ({ ...was, [name]: choice }))}
                onValue={(name, value) => setValues((was) => ({ ...was, [name]: value }))}
              />
            )}
            {plan.checklist.length > 0 && (
              <Text size="sm" c="var(--app-text-secondary)">
                Afterwards, {plan.checklist.length} {plan.checklist.length === 1 ? 'thing is' : 'things are'} left on
                the setup checklist.
              </Text>
            )}
          </>
        )}
        {redirectReason && (
          <Text size="sm" c="var(--app-warning-fg)">
            {redirectReason}
          </Text>
        )}
        {problem && (
          <Alert color="red" icon={<IconAlertTriangle size={16} />}>
            {problem}
          </Alert>
        )}
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose} disabled={submitting}>
            Cancel
          </Button>
          {plan && redirectReason && (
            <Anchor href={installPageHref} target="_blank" rel="noopener noreferrer" size="sm">
              Open the install page
            </Anchor>
          )}
          {plan && !redirectReason && (
            <Button onClick={install} loading={submitting} disabled={planning || missingSecretValue}>
              Install and add
            </Button>
          )}
        </Group>
      </Stack>
    );
  };

  return (
    <Modal
      opened
      onClose={onClose}
      title={`Install and add ${entry.label}`}
      size="lg"
      closeOnClickOutside={!submitting}
      closeOnEscape={!submitting}
    >
      {body()}
    </Modal>
  );
}
