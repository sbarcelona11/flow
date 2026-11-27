import { Alert, Button, Group, Loader, Stack, Text } from '@mantine/core';
import { useCallback, useEffect, useState } from 'react';

import type { ModuleDefinition } from '@/types/generated';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import {
  AdvancedJson,
  CallLine,
  EffectLine,
  ReviewProblem,
  ReviewSection,
  SecretLines,
} from 'shared/resources/connectors/reviewParts';
import {
  CHANGED_WHILE_OPEN,
  isContentChanged,
  packageLine,
  type PackageSource,
  plainLine,
  proposedBy,
} from 'shared/resources/connectors/reviewText';
import {
  approveCompanyProjectModuleDefinitionPath,
  companyProjectModuleDefinitionPath,
  rejectCompanyProjectModuleDefinitionPath,
} from 'shared/routes';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';

import type { PreviousContents, PublishDialogProps } from '../Packages/PublishDialog';
import { slugOf } from '../Packages/slugOf';

interface BlockReviewDrawerProps {
  projectId: number;
  definitionId: number | null;
  canAct: boolean;
  canPublish: boolean;
  onShare: (preselected: NonNullable<PublishDialogProps['preselected']>) => void;
  onClose: () => void;
  onChanged: () => void;
}

interface Sharing {
  shareable: boolean;
  reason: string | null;
  package: {
    slug: string;
    name: string;
    ref: string;
    latestVersion: number;
    revocationKind: string | null;
    contents?: PreviousContents;
  } | null;
  sharedThisVersion: boolean;
  usedByCount: number;
  usedBy: string[];
  connectorIds: number[];
}

type ShownDefinition = ModuleDefinition & { packageSource?: PackageSource | null; sharing?: Sharing | null };

const JSON_HEADERS = { 'Content-Type': 'application/json' };

const asRecord = (value: unknown): Record<string, unknown> =>
  value && typeof value === 'object' && !Array.isArray(value) ? (value as Record<string, unknown>) : {};

const portLines = (ports: unknown) =>
  Object.entries(asRecord(ports)).map(([name, type]) => plainLine(`${name}: ${String(type)}`, 120));

const settingNames = (manifest: Record<string, unknown> | null) =>
  Object.keys(asRecord(asRecord(manifest?.config).properties));

const failure = (error: unknown) =>
  error instanceof ApiError || error instanceof Error ? error.message : 'That did not work. Try again.';

/** Approve and Reject only ever run on a click, and Approve sends the digest of the definition shown here. */
export function BlockReviewDrawer({
  projectId,
  definitionId,
  canAct,
  canPublish,
  onShare,
  onClose,
  onChanged,
}: BlockReviewDrawerProps) {
  const [definition, setDefinition] = useState<ShownDefinition | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [changed, setChanged] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = useCallback(
    async (id: number) => {
      try {
        setDefinition(await apiRequest<ShownDefinition>(companyProjectModuleDefinitionPath(projectId, id)));
      } catch (error) {
        setProblem(failure(error));
      }
    },
    [projectId],
  );

  useEffect(() => {
    setDefinition(null);
    setProblem(null);
    setChanged(false);
    if (definitionId !== null) void load(definitionId);
  }, [definitionId, load]);

  const post = async (path: string, body?: unknown) => {
    if (!definition) return;
    setBusy(true);
    setProblem(null);
    try {
      await apiRequest(path, { method: 'POST', headers: JSON_HEADERS, body: JSON.stringify(body ?? {}) });
      onChanged();
      onClose();
    } catch (error) {
      if (isContentChanged(error)) {
        setChanged(true);
        await load(definition.id);
      } else {
        setProblem(failure(error));
      }
    } finally {
      setBusy(false);
    }
  };

  const waiting = definition?.reviewState === 'waiting';
  const manifest = definition?.manifest ?? null;
  const calls = definition?.calls ?? null;
  const settings = settingNames(manifest);
  const ports = asRecord(asRecord(manifest).ports);
  const portsIn = portLines(ports.in);
  const portsOut = portLines(ports.out);

  return (
    <ResourceDrawer
      opened={definitionId !== null}
      onClose={onClose}
      title={definition ? `Review: ${definition.label}` : 'Review a block'}
      footer={
        canAct && waiting && definition ? (
          <Group grow>
            <Button
              variant="default"
              disabled={busy}
              onClick={() => post(rejectCompanyProjectModuleDefinitionPath(projectId, definition.id))}
            >
              Reject
            </Button>
            <Button
              loading={busy}
              onClick={() =>
                post(approveCompanyProjectModuleDefinitionPath(projectId, definition.id), {
                  expectedDigest: definition.reviewDigest,
                })
              }
            >
              Approve and enable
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
        {!definition && !problem && <Loader size="sm" aria-label="Loading the block" />}
        {definition && (
          <>
            <Stack gap={2}>
              <Text fz={14} fw={600}>
                {plainLine(definition.label, 120)}
              </Text>
              <Text fz={12} c="dimmed" ff="monospace">
                {plainLine(definition.key, 120)}
              </Text>
              <Text fz={12} c="dimmed">
                {proposedBy(definition.origin, definition.originSessionId, definition.createdBy?.name ?? null)}
              </Text>
              {definition.packageSource && (
                <Text fz={12} c="dimmed">
                  {packageLine(definition.packageSource)}
                </Text>
              )}
              {definition.description && <Text fz={13}>{plainLine(definition.description, 500)}</Text>}
            </Stack>

            {definition.status === 'invalid' && definition.reason && (
              <Alert color="red" variant="light" title="This block is not usable yet">
                {plainLine(definition.reason, 300)}
              </Alert>
            )}

            <ReviewSection title="What it calls">
              {calls?.resolved && calls.method && calls.path && calls.host ? (
                <>
                  <CallLine
                    method={plainLine(calls.method, 10)}
                    path={plainLine(calls.path, 300)}
                    host={plainLine(calls.host, 200)}
                  />
                  <Text
                    fz={12}
                    c="dimmed"
                  >{`The ${plainLine(calls.operation, 120)} operation of ${plainLine(calls.connector, 120)}.`}</Text>
                  {calls.replaced && (
                    <Text fz={12} c="red">
                      {`This block was reviewed against another connector named ${plainLine(calls.connector, 120)}, so it cannot be used. Save a new version to review it again.`}
                    </Text>
                  )}
                  {calls.connectorState && calls.connectorState !== 'reviewed' && (
                    <Text fz={12} c="orange">
                      {`That connector is ${calls.connectorState === 'waiting' ? 'waiting for review' : calls.connectorState}, so the block cannot run yet.`}
                    </Text>
                  )}
                </>
              ) : (
                <Text fz={13}>
                  {calls
                    ? 'The connector or operation it names was not found in this project.'
                    : 'This block does not call a REST API.'}
                </Text>
              )}
            </ReviewSection>

            {calls?.resolved && (
              <ReviewSection title="Which secret goes where">
                <SecretLines bindings={calls.secretBindings ?? []} />
              </ReviewSection>
            )}

            <ReviewSection title="What it does">
              <EffectLine effect={calls?.effect ?? (asRecord(manifest).effect as string | undefined)} />
            </ReviewSection>

            <ReviewSection title="Settings and ports">
              <Text fz={13}>
                {settings.length > 0
                  ? `Settings: ${settings.map((name) => plainLine(name, 80)).join(', ')}`
                  : 'No settings.'}
              </Text>
              <Text fz={13}>{portsIn.length > 0 ? `Takes: ${portsIn.join(', ')}` : 'Takes nothing.'}</Text>
              <Text fz={13}>{portsOut.length > 0 ? `Gives: ${portsOut.join(', ')}` : 'Gives nothing.'}</Text>
            </ReviewSection>

            {definition.reviewState === 'rejected' && <Text fz={13}>This block was rejected.</Text>}
            {definition.reviewState === 'reviewed' && <Text fz={13}>This block was already reviewed.</Text>}

            {definition.sharing && (
              <SharingSection
                sharing={definition.sharing}
                canPublish={canPublish}
                onShare={() =>
                  onShare({
                    blockIds: [definition.id],
                    connectorIds: definition.sharing?.connectorIds ?? [],
                    slug: definition.sharing?.package?.slug ?? slugOf(definition.label),
                    name: definition.sharing?.package?.name ?? definition.label,
                    shared: Boolean(definition.sharing?.package),
                    previous: definition.sharing?.package?.contents,
                  })
                }
              />
            )}

            <AdvancedJson value={manifest} label="Advanced: the manifest" />
          </>
        )}
      </Stack>
    </ResourceDrawer>
  );
}

const usedByLine = (sharing: Sharing) => {
  const { usedByCount, usedBy } = sharing;
  if (usedByCount === 0) return 'Not used by any project yet.';
  const noun = usedByCount === 1 ? 'project' : 'projects';
  const names = usedBy.map((name) => plainLine(name, 80)).join(', ');
  const hidden = usedByCount - usedBy.length;
  if (names === '') return `Used by ${usedByCount} ${noun} (${hidden} you can't open)`;
  return `Used by ${usedByCount} ${noun}: ${names}${hidden > 0 ? ` and ${hidden} more you can't open` : ''}`;
};

function SharingSection({
  sharing,
  canPublish,
  onShare,
}: {
  sharing: Sharing;
  canPublish: boolean;
  onShare: () => void;
}) {
  const shared = sharing.package;
  return (
    <ReviewSection title="Sharing">
      {shared && (
        <>
          <Text fz={13}>{`Shared as ${plainLine(shared.ref, 160)}`}</Text>
          {shared.revocationKind && (
            <Text fz={12} c="red">{`That package was ${plainLine(shared.revocationKind, 20)} by its publisher.`}</Text>
          )}
          <Text fz={13}>{usedByLine(sharing)}</Text>
        </>
      )}
      {!sharing.shareable ? (
        <Text fz={13}>{sharing.reason ? plainLine(sharing.reason, 200) : 'This block cannot be shared.'}</Text>
      ) : shared && sharing.sharedThisVersion ? (
        <Text fz={13}>{`This version is already in ${plainLine(shared.ref, 160)}.`}</Text>
      ) : (
        <>
          {!shared && <Text fz={13}>Only this project can use this block.</Text>}
          <Button variant="default" size="xs" disabled={!canPublish} onClick={onShare}>
            {shared ? 'Publish a new version' : 'Share with your company'}
          </Button>
          {!canPublish && (
            <Text fz={12} c="dimmed">
              You can&apos;t publish this project&apos;s packages.
            </Text>
          )}
        </>
      )}
    </ReviewSection>
  );
}
