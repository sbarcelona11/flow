import { router } from '@inertiajs/react';
import { Alert, Button, Card, Group, List, Stack, Text, Title } from '@mantine/core';
import { useState } from 'react';

import { plainLine } from 'shared/resources/connectors/reviewText';
import { companyProjectTemplateInstallPath } from 'shared/routes';

export interface Revocation {
  kind: 'revoked' | 'withdrawn';
  reason: string;
}

export interface UninstallBlocker {
  workflow: { id: number; name: string } | null;
  step: { id: number; name: string } | null;
  what: string;
}

export interface UninstallState {
  uninstalledAt: string | null;
  canUninstall: boolean;
  blockers: UninstallBlocker[];
}

export function RevocationNotice({ revocation }: { revocation?: Revocation | null }) {
  if (!revocation) return null;

  const reason = `${plainLine(revocation.reason, 200)}.`;
  if (revocation.kind === 'revoked') {
    return (
      <Alert color="red" variant="light" role="alert" title="Revoked by its publisher">
        <Stack gap={4}>
          <Text size="sm">{reason}</Text>
          <Text size="sm">
            Its connectors and blocks are disabled, and runs that use them are refused. Uninstall it, then install a
            version that is not revoked.
          </Text>
        </Stack>
      </Alert>
    );
  }
  return (
    <Alert color="yellow" variant="light" title="Withdrawn by its publisher">
      <Stack gap={4}>
        <Text size="sm">{reason}</Text>
        <Text size="sm">It keeps working here, but it can no longer be installed again.</Text>
      </Stack>
    </Alert>
  );
}

const blockerLine = ({ workflow, step, what }: UninstallBlocker) => {
  const where = [workflow && plainLine(workflow.name, 120), step && plainLine(step.name, 120)]
    .filter(Boolean)
    .join(' · ');
  return where ? `${where} ${plainLine(what, 300)}` : plainLine(what, 300);
};

export function UninstallCard({
  projectId,
  installId,
  uninstall,
}: {
  projectId: number;
  installId: number;
  uninstall?: UninstallState;
}) {
  const [confirming, setConfirming] = useState(false);
  const [removing, setRemoving] = useState(false);
  if (!uninstall) return null;

  if (uninstall.uninstalledAt) {
    return (
      <Text size="sm" c="var(--app-text-secondary)">
        This package was uninstalled. Its connectors and blocks are archived; workflows, agents and config items stay.
      </Text>
    );
  }

  const remove = () => {
    setRemoving(true);
    router.delete(companyProjectTemplateInstallPath(projectId, installId), {
      preserveScroll: true,
      onFinish: () => setRemoving(false),
    });
  };

  return (
    <Card withBorder padding="lg" radius="md">
      <Stack gap="sm">
        <Title order={2} size="h4">
          Uninstall
        </Title>
        <Text size="sm" c="var(--app-text-secondary)">
          Archives the connectors and blocks this package installed. Workflows, agents and config items stay, and runs
          already recorded keep their history.
        </Text>
        {uninstall.blockers.length > 0 ? (
          <Stack gap={4}>
            <Text size="sm" fw={600}>
              Change these first:
            </Text>
            <List size="sm">
              {uninstall.blockers.map((blocker, index) => (
                <List.Item key={`${blocker.step?.id ?? 'package'}-${index}`}>{blockerLine(blocker)}</List.Item>
              ))}
            </List>
          </Stack>
        ) : (
          uninstall.canUninstall &&
          (confirming ? (
            <Group gap="sm">
              <Button color="red" onClick={remove} loading={removing}>
                Yes, uninstall
              </Button>
              <Button variant="subtle" color="gray" onClick={() => setConfirming(false)}>
                Cancel
              </Button>
            </Group>
          ) : (
            <Group>
              <Button color="red" variant="light" onClick={() => setConfirming(true)}>
                Uninstall
              </Button>
            </Group>
          ))
        )}
      </Stack>
    </Card>
  );
}
