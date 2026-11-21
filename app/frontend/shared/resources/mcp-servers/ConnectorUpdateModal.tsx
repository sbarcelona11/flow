import { router } from '@inertiajs/react';
import { Alert, Button, Checkbox, Code, Group, Loader, Modal, Stack, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { IconArrowUpCircle } from '@tabler/icons-react';
import { useCallback, useEffect, useState, type FC } from 'react';

import type { MCPServer } from '@/types/generated';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { ReviewProblem, ReviewSection } from 'shared/resources/connectors/reviewParts';
import { isContentChanged, plainLine } from 'shared/resources/connectors/reviewText';
import { connectorUpdateCompanyProjectMCPServerPath, updateConnectorCompanyProjectMCPServerPath } from 'shared/routes';

type Destination =
  { transport: 'stdio'; commandLine: string } | { transport: 'http' | 'sse'; origin: string; url: string };

interface StoredSecret {
  id: string;
  field: 'headers' | 'env';
  key: string;
  configItems: string[];
}

interface UpdatePlan {
  fromVersion: string | null;
  toVersion: string | null;
  blocked: boolean;
  blockedReason: string | null;
  from: Destination;
  to: Destination | null;
  destinationChanged: boolean;
  secrets: StoredSecret[];
  requiredInputs: string[];
  digest: string | null;
}

interface Applied {
  name: string;
  version: string;
  droppedSecrets: StoredSecret[];
}

interface ConnectorUpdateModalProps {
  server: MCPServer | null;
  projectId: number;
  onClose: () => void;
}

const PLAN_CHANGED =
  'The registry changed this update while you were looking at it. The new plan is shown below; look it over again.';

const JSON_HEADERS = { 'Content-Type': 'application/json' };

const failure = (error: unknown) =>
  error instanceof ApiError || error instanceof Error ? error.message : 'That did not work. Try again.';

const hostOf = (origin: string) => {
  try {
    return new URL(origin).host;
  } catch {
    return origin;
  }
};

const destinationLine = (destination: Destination) =>
  destination.transport === 'stdio'
    ? plainLine(destination.commandLine, 400)
    : plainLine(hostOf(destination.origin), 200);

const secretSource = (secret: StoredSecret) =>
  secret.configItems.length > 0
    ? `Config Item ${secret.configItems.map((item) => plainLine(item, 80)).join(', ')}`
    : 'a value entered earlier';

function DestinationLine({ destination }: { destination: Destination }) {
  return (
    <Text fz={13} ff="monospace" style={{ wordBreak: 'break-all' }}>
      {destinationLine(destination)}
    </Text>
  );
}

/**
 * Shows the plan the registry serves for the new version, and applies exactly that plan: the digest goes back with the
 * request, and the server refuses it if the registry moved since. When the destination changes, a stored value goes
 * to it only if it is ticked here.
 */
export const ConnectorUpdateModal: FC<ConnectorUpdateModalProps> = ({ server, projectId, onClose }) => {
  const [plan, setPlan] = useState<UpdatePlan | null>(null);
  const [confirmed, setConfirmed] = useState<string[]>([]);
  const [problem, setProblem] = useState<string | null>(null);
  const [changed, setChanged] = useState(false);
  const [submitting, setSubmitting] = useState(false);

  const load = useCallback(
    async (id: number) => {
      setPlan(null);
      setConfirmed([]);
      try {
        setPlan(await apiRequest<UpdatePlan>(connectorUpdateCompanyProjectMCPServerPath(projectId, id)));
      } catch (error) {
        setProblem(failure(error));
      }
    },
    [projectId],
  );

  useEffect(() => {
    setProblem(null);
    setChanged(false);
    if (server) void load(server.id);
  }, [server, load]);

  const toggle = (id: string, checked: boolean) =>
    setConfirmed((current) => (checked ? [...current, id] : current.filter((item) => item !== id)));

  const apply = async () => {
    if (!server || !plan?.digest) return;
    setSubmitting(true);
    setProblem(null);
    try {
      const applied = await apiRequest<Applied>(updateConnectorCompanyProjectMCPServerPath(projectId, server.id), {
        method: 'POST',
        headers: JSON_HEADERS,
        body: JSON.stringify({ expected_digest: plan.digest, confirmed_secrets: confirmed }),
      });
      const dropped = applied.droppedSecrets.map((secret) => plainLine(secret.key, 80));
      notifications.show({
        color: dropped.length > 0 ? 'yellow' : 'green',
        message:
          `${plainLine(applied.name, 120)} updated to ${plainLine(applied.version, 40)}.` +
          (dropped.length > 0 ? ` Enter ${dropped.join(', ')} again: they were not sent to the new destination.` : ''),
      });
      router.reload({ only: ['mcpServers', 'waitingServers', 'awaitingReviewCount'] });
      onClose();
    } catch (error) {
      if (isContentChanged(error)) {
        setChanged(true);
        await load(server.id);
      } else {
        setProblem(failure(error));
      }
    } finally {
      setSubmitting(false);
    }
  };

  const to = plan?.to ?? null;

  return (
    <Modal opened={!!server} onClose={onClose} title={`Update ${server?.name ?? ''}`} size="md">
      {server && (
        <Stack gap="md">
          {changed && (
            <Alert color="yellow" variant="light" role="alert">
              {PLAN_CHANGED}
            </Alert>
          )}
          <ReviewProblem message={problem} />
          {!plan && !problem && <Loader size="sm" aria-label="Loading the update" />}
          {plan && (
            <>
              <Group gap={8} align="center">
                <Code>{plainLine(plan.fromVersion, 40) || '—'}</Code>
                <Text fz={13} c="dimmed">
                  to
                </Text>
                <Code>{plainLine(plan.toVersion, 40)}</Code>
              </Group>

              {plan.blocked && (
                <Alert color="red" variant="light" role="alert">
                  {plainLine(plan.blockedReason, 300)}
                </Alert>
              )}

              {to && (
                <ReviewSection title={to.transport === 'stdio' ? 'Runs' : 'Connects to'}>
                  {plan.destinationChanged ? (
                    <Stack gap={2} aria-label="Destination change" role="group">
                      <Text fz={13}>Destination changes from</Text>
                      <DestinationLine destination={plan.from} />
                      <Text fz={13}>to</Text>
                      <DestinationLine destination={to} />
                    </Stack>
                  ) : (
                    <DestinationLine destination={to} />
                  )}
                </ReviewSection>
              )}

              {to && plan.secrets.length > 0 && (
                <ReviewSection title="Stored values">
                  {plan.destinationChanged ? (
                    <Stack gap={6}>
                      <Text fz={13}>
                        These were approved for the old destination. Tick each one to send it to the new one; anything
                        left unticked is cleared, and you enter it again after the update.
                      </Text>
                      {plan.secrets.map((secret) => (
                        <Checkbox
                          key={secret.id}
                          checked={confirmed.includes(secret.id)}
                          onChange={(event) => toggle(secret.id, event.currentTarget.checked)}
                          label={`Send ${plainLine(secret.key, 80)} (${secretSource(secret)}) to ${destinationLine(to)}`}
                        />
                      ))}
                    </Stack>
                  ) : (
                    <Text fz={13}>
                      {`Kept for the same destination: ${plan.secrets.map((secret) => plainLine(secret.key, 80)).join(', ')}`}
                    </Text>
                  )}
                </ReviewSection>
              )}

              {plan.requiredInputs.length > 0 && (
                <Text fz={13}>
                  {`This version also asks for ${plan.requiredInputs.map((key) => plainLine(key, 80)).join(', ')}; set it on the server after the update.`}
                </Text>
              )}

              <Alert color="blue" variant="light" icon={<IconArrowUpCircle size={16} />}>
                Whatever this version declares becomes the new approved baseline, so tool changes that come with it will
                not be reported as drift.
              </Alert>
            </>
          )}

          <Group justify="flex-end">
            <Button variant="default" onClick={onClose}>
              Not now
            </Button>
            <Button loading={submitting} disabled={!plan || plan.blocked || !plan.digest} onClick={() => void apply()}>
              Update
            </Button>
          </Group>
        </Stack>
      )}
    </Modal>
  );
};
