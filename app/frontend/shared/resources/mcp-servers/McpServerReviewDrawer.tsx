import { Alert, Button, Group, Loader, Stack, Text } from '@mantine/core';
import { useCallback, useEffect, useState } from 'react';

import type { MCPServer } from '@/types/generated';

import { type ActionEffect, EFFECT_LABELS } from 'shared/lib/actionEffects';
import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { postNavigate } from 'shared/lib/postNavigate';
import { ReviewProblem, ReviewSection, SecretLines } from 'shared/resources/connectors/reviewParts';
import { CHANGED_WHILE_OPEN, isContentChanged, plainLine, proposedBy } from 'shared/resources/connectors/reviewText';
import {
  approveCompanyProjectMCPServerPath,
  rejectCompanyProjectMCPServerPath,
  reviewCompanyProjectMCPServerPath,
} from 'shared/routes';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';

type Destination =
  { transport: 'stdio'; commandLine: string } | { transport: 'http' | 'sse'; origin: string; url: string };

interface LiteralValue {
  field: 'headers' | 'env';
  key: string;
  /** null when the value is hidden: a person typed it, or it sits in a credential-named key. */
  value: string | null;
  writtenBy: 'agent' | 'person';
}

interface McpServerReview {
  server: MCPServer;
  digest: string;
  destination: Destination;
  secretDestinations: { configItem: string; goesTo: string }[];
  literalValues: LiteralValue[];
  tools: { name: string; effect: string }[];
  proposedIn: { origin: MCPServer['origin']; sessionId: number | null; createdBy: string | null };
}

interface Approved extends McpServerReview {
  toolsLoaded: boolean;
  needsAuth: boolean;
}

interface McpServerReviewDrawerProps {
  projectId: number;
  serverId: number | null;
  canAct: boolean;
  /** Where the OAuth round trip returns to after "Connect". */
  returnTo: string;
  onClose: () => void;
  onChanged: () => void;
}

const JSON_HEADERS = { 'Content-Type': 'application/json' };

const STATE_TEXT = { waiting: 'Waiting for review', reviewed: 'Approved', rejected: 'Rejected' } as const;

const failure = (error: unknown) =>
  error instanceof ApiError || error instanceof Error ? error.message : 'That did not work. Try again.';

const hostOf = (origin: string) => {
  try {
    return new URL(origin).host;
  } catch {
    return origin;
  }
};

const effectLabel = (effect: string) =>
  effect in EFFECT_LABELS ? EFFECT_LABELS[effect as ActionEffect] : plainLine(effect, 40);

const WRITTEN_BY = { agent: 'written by the agent', person: 'typed into the form' } as const;

function LiteralLine({ row }: { row: LiteralValue }) {
  const where = row.field === 'headers' ? 'header' : 'env';
  const key = (
    <Text span fw={600} ff="monospace">
      {plainLine(row.key, 80)}
    </Text>
  );
  if (row.value === null) {
    return (
      <Text fz={13}>
        {row.writtenBy === 'agent' ? 'A hidden value is sent in ' : 'A value typed into the form is sent in '}
        {key}
      </Text>
    );
  }
  return (
    <Text fz={13} style={{ wordBreak: 'break-all' }}>
      {key}
      {` (${where}, ${WRITTEN_BY[row.writtenBy]}): `}
      <Text span ff="monospace">
        {plainLine(row.value, 2000)}
      </Text>
    </Text>
  );
}

function ToolsOutcome({ result, returnTo, serverId }: { result: Approved; returnTo: string; serverId: number }) {
  if (result.toolsLoaded) return <Text fz={13}>Tools loaded.</Text>;
  if (result.destination.transport === 'stdio') {
    return <Text fz={13}>Approved. Its tools are not listed here: the command runs inside the agent container.</Text>;
  }
  if (result.needsAuth) {
    return (
      <Group justify="space-between" wrap="nowrap">
        <Text fz={13}>Connect this server to load its tools.</Text>
        <Button size="xs" onClick={() => postNavigate(`/oauth/mcp/${serverId}/connect`, { return_to: returnTo })}>
          Connect
        </Button>
      </Group>
    );
  }
  return <Text fz={13}>Approved, but its tools did not load. Use Load tools on its row to try again.</Text>;
}

/**
 * What a proposed MCP server asks to be trusted with: where it connects or what it runs, which Config Item is sent
 * where, and who proposed it. Approve sends the digest of what is shown here; nothing is approved without that click.
 */
export function McpServerReviewDrawer({
  projectId,
  serverId,
  canAct,
  returnTo,
  onClose,
  onChanged,
}: McpServerReviewDrawerProps) {
  const [review, setReview] = useState<McpServerReview | null>(null);
  const [approved, setApproved] = useState<Approved | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [changed, setChanged] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = useCallback(
    async (id: number) => {
      try {
        setReview(await apiRequest<McpServerReview>(reviewCompanyProjectMCPServerPath(projectId, id)));
      } catch (error) {
        setProblem(failure(error));
      }
    },
    [projectId],
  );

  useEffect(() => {
    setReview(null);
    setApproved(null);
    setProblem(null);
    setChanged(false);
    if (serverId !== null) void load(serverId);
  }, [serverId, load]);

  const shown = approved ?? review;
  const server = shown?.server ?? null;
  const deciding = !approved && server?.reviewState === 'waiting';

  const send = async (path: string, body: unknown, done: (response: Approved) => void) => {
    if (!server) return;
    setBusy(true);
    setProblem(null);
    try {
      done(await apiRequest<Approved>(path, { method: 'POST', headers: JSON_HEADERS, body: JSON.stringify(body) }));
      onChanged();
    } catch (error) {
      if (isContentChanged(error)) {
        setChanged(true);
        await load(server.id);
      } else {
        setProblem(failure(error));
      }
    } finally {
      setBusy(false);
    }
  };

  const approve = () => {
    if (!server || !review) return;
    void send(
      approveCompanyProjectMCPServerPath(projectId, server.id),
      { expected_digest: review.digest },
      setApproved,
    );
  };

  const reject = () => {
    if (!server) return;
    void send(rejectCompanyProjectMCPServerPath(projectId, server.id), {}, onClose);
  };

  return (
    <ResourceDrawer
      opened={serverId !== null}
      onClose={onClose}
      title={server ? `Review: ${server.name}` : 'Review an MCP server'}
      footer={
        canAct && deciding ? (
          <Group grow>
            <Button variant="default" disabled={busy} onClick={reject}>
              Reject
            </Button>
            <Button loading={busy} onClick={approve}>
              Approve
            </Button>
          </Group>
        ) : undefined
      }
    >
      <Stack gap="md">
        {changed && (
          <Alert color="yellow" variant="light" role="alert">
            {CHANGED_WHILE_OPEN}
          </Alert>
        )}
        <ReviewProblem message={problem} />
        {!shown && !problem && <Loader size="sm" aria-label="Loading the MCP server" />}
        {shown && server && (
          <>
            <Stack gap={2}>
              <Text fz={14} fw={600}>
                {plainLine(server.name, 120)}
              </Text>
              <Text fz={12} c="dimmed">
                {STATE_TEXT[server.reviewState]}
              </Text>
              <Text fz={12} c="dimmed">
                {proposedBy(shown.proposedIn.origin, shown.proposedIn.sessionId, shown.proposedIn.createdBy)}
              </Text>
              {server.connectorName && (
                <Text fz={12} c="dimmed">
                  {`Catalog connector ${plainLine(server.connectorName, 120)} ${plainLine(server.connectorVersion, 40)}`.trim()}
                </Text>
              )}
              {server.description && <Text fz={13}>{plainLine(server.description, 500)}</Text>}
            </Stack>

            {approved && (
              <ReviewSection title="Result">
                <ToolsOutcome result={approved} returnTo={returnTo} serverId={server.id} />
              </ReviewSection>
            )}

            <ReviewSection title={shown.destination.transport === 'stdio' ? 'Runs' : 'Connects to'}>
              {shown.destination.transport === 'stdio' ? (
                <Text fz={13} ff="monospace" style={{ wordBreak: 'break-all' }}>
                  {plainLine(shown.destination.commandLine, 400)}
                </Text>
              ) : (
                <>
                  <Text fz={13} fw={600} style={{ wordBreak: 'break-all' }}>
                    {plainLine(hostOf(shown.destination.origin), 200)}
                  </Text>
                  <Text fz={12} c="dimmed" ff="monospace" style={{ wordBreak: 'break-all' }}>
                    {plainLine(shown.destination.url, 300)}
                  </Text>
                </>
              )}
            </ReviewSection>

            <ReviewSection title="Which secret goes where">
              <SecretLines
                bindings={shown.secretDestinations.map(
                  (row) => `${plainLine(row.configItem, 120)} → ${plainLine(row.goesTo, 200)}`,
                )}
              />
              {shown.literalValues.map((row) => (
                <LiteralLine key={`${row.field}.${row.key}`} row={row} />
              ))}
            </ReviewSection>

            <ReviewSection title={`Tools (${shown.tools.length})`}>
              {shown.tools.length === 0 ? (
                <Text fz={13}>
                  {shown.destination.transport === 'stdio'
                    ? 'Its tools are not listed here: the command runs inside the agent container.'
                    : 'Its tools load after you approve it.'}
                </Text>
              ) : (
                shown.tools.map((tool) => (
                  <Group key={tool.name} gap="sm" wrap="nowrap">
                    <Text fz={13} ff="monospace">
                      {plainLine(tool.name, 120)}
                    </Text>
                    <Text fz={13} fw={600}>
                      {effectLabel(tool.effect)}
                    </Text>
                  </Group>
                ))
              )}
            </ReviewSection>
          </>
        )}
      </Stack>
    </ResourceDrawer>
  );
}
