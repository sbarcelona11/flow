import { Alert, Button, Group, Loader, Stack, Text } from '@mantine/core';
import { useCallback, useEffect, useState } from 'react';

import type { ApiConnector, ApiOperation, ModuleDefinition } from '@/types/generated';

import { unitCostLine } from 'shared/lib/actionCost';
import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { formatCostCents } from 'shared/lib/formatUsage';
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
  plainLine,
  packageLine,
  type PackageSource,
  proposedBy,
  schemaSummary,
} from 'shared/resources/connectors/reviewText';
import { imageLine } from 'shared/resources/packages/imageLine';
import {
  approveCompanyProjectApiConnectorPath,
  rejectCompanyProjectApiConnectorPath,
  reviewCompanyProjectApiConnectorPath,
} from 'shared/routes';
import { ResourceDrawer } from 'shared/ui/ResourceDrawer';

import { AUTH_LABELS } from './apiConnectorLabels';
import { DEFAULT_MAX_PAGES } from './paginationConfig';

interface ConnectorReview {
  connector: ApiConnector;
  host: string;
  secretBindings: string[];
  operations: ApiOperation[];
  blocks: ModuleDefinition[];
  packageSource?: PackageSource | null;
}

interface ConnectorReviewDrawerProps {
  projectId: number;
  connectorId: number | null;
  canAct: boolean;
  onClose: () => void;
  onChanged: () => void;
}

const JSON_HEADERS = { 'Content-Type': 'application/json' };

const STATE_TEXT = { waiting: 'Waiting for review', reviewed: 'Approved', rejected: 'Rejected' } as const;

const failure = (error: unknown) =>
  error instanceof ApiError || error instanceof Error ? error.message : 'That did not work. Try again.';

const asRecord = (value: unknown): Record<string, unknown> =>
  value && typeof value === 'object' && !Array.isArray(value) ? (value as Record<string, unknown>) : {};

/** What the digest covers beyond the result hosts, one line each: where the handle comes from, what is polled, what a result may be. */
function asyncLines(operation: ApiOperation): string[] {
  const config = operation.asyncConfig;
  if (!config) return [];
  const handle = asRecord(config.handle);
  const status = asRecord(config.status);
  const result = asRecord(config.result);
  const lines: string[] = [];
  if (typeof handle.body_path === 'string')
    lines.push(`Reads the job handle from the response field ${plainLine(handle.body_path, 80)}`);
  if (typeof handle.header === 'string')
    lines.push(`Reads the job handle from the ${plainLine(handle.header, 80)} header`);
  if (typeof status.path === 'string')
    lines.push(`Polls GET ${plainLine(status.path, 300)} with the connector's sign-in`);
  if (typeof config.idempotency_header === 'string')
    lines.push(`Sends an idempotency key in ${plainLine(config.idempotency_header, 80)}`);
  if (Array.isArray(result.content_types)) {
    lines.push(`Accepts files of type ${result.content_types.map((type) => plainLine(String(type), 80)).join(', ')}`);
  }
  return lines;
}

const FLOW_LABELS: Record<string, string> = {
  authorization_code: 'Authorization code',
  client_credentials: 'Client credentials',
};

const authText = (connector: ApiConnector, key: string, max: number): string | null => {
  const value = connector.authConfig[key];
  return typeof value === 'string' ? plainLine(value, max) : null;
};

/** The sign-in settings of an OAuth 2.0 connector: where the token comes from, where a person approves, and for what. */
function oauthLines(connector: ApiConnector): string[] {
  const { flow, scopes } = connector.authConfig;
  const lines: string[] = [];
  if (typeof flow === 'string') lines.push(`Sign-in flow: ${FLOW_LABELS[flow] ?? plainLine(flow, 40)}`);
  const tokenUrl = authText(connector, 'token_url', 300);
  if (tokenUrl) lines.push(`Token URL: ${tokenUrl}`);
  const authorizationUrl = authText(connector, 'authorization_url', 300);
  if (authorizationUrl) lines.push(`Authorization URL: ${authorizationUrl}`);
  const names = Array.isArray(scopes) ? scopes.map((scope) => plainLine(String(scope), 200)) : [];
  const { token_auth: tokenAuth, extra_authorize_params: extra } = connector.authConfig;
  if (tokenAuth === 'basic' || tokenAuth === 'body')
    lines.push(
      `Client sent with the token request: ${tokenAuth === 'basic' ? 'As HTTP Basic' : 'In the request body'}`,
    );
  if (extra && typeof extra === 'object' && !Array.isArray(extra) && Object.keys(extra).length > 0) {
    const pairs = Object.entries(extra).map(
      ([name, value]) => `${plainLine(name, 64)}=${plainLine(String(value), 200)}`,
    );
    lines.push(`Extra sign-in parameters: ${pairs.join(', ')}`);
  }
  lines.push(names.length > 0 ? `Scopes: ${names.join(', ')}` : 'Scopes: none');
  return lines;
}

/** The image an operation takes out of its answer, and where it reads it from; both are covered by the digest. */
function imageOutputLine(operation: ApiOperation): string | null {
  if (!operation.responseFile) return null;
  const path = operation.responseFiles?.[0]?.data_path;
  const from = typeof path === 'string' ? `, read from ${plainLine(path, 120)}` : '';
  return `${imageLine(operation.responseFile)}${from}`;
}

/** How a read operation walks the pages of a list; each part is something the digest covers. */
function paginationLine(operation: ApiOperation): string | null {
  const config = operation.paginationConfig;
  if (!config) return null;
  const text = (key: string) => (typeof config[key] === 'string' ? plainLine(config[key], 80) : null);
  const pages = Number.isInteger(config.max_pages) ? Number(config.max_pages) : DEFAULT_MAX_PAGES;
  const parts: string[] = [];
  let how = 'Follows pages';
  switch (config.kind) {
    case 'cursor':
      how = 'Follows pages by cursor';
      parts.push(
        `sends it in ${text('cursor_param') ?? '?'}`,
        `reads the next one from ${text('next_cursor_path') ?? '?'}`,
      );
      break;
    case 'page':
      how = 'Follows pages by page number';
      parts.push(`sends the number in ${text('page_param') ?? '?'}`);
      if (text('size_param'))
        parts.push(`asks for ${plainLine(String(config.size ?? ''), 10)} per page in ${text('size_param')}`);
      break;
    case 'offset':
      how = 'Follows pages by offset';
      parts.push(
        `sends the offset in ${text('offset_param') ?? '?'}`,
        `${plainLine(String(config.limit ?? ''), 10)} per page in ${text('limit_param') ?? '?'}`,
      );
      break;
    case 'link_header':
      how = 'Follows pages by Link header';
      parts.push('only links on the connector host');
      break;
    default:
      parts.push('with a setting this screen does not know');
  }
  if (text('items_path')) parts.push(`takes the list from ${text('items_path')}`);
  parts.push(`at most ${pages} pages`);
  return `${how}: ${parts.join(', ')}`;
}

/**
 * What a connector asks to be trusted with: the host, which secret goes there, and every operation proposed with it.
 * Approve sends the digests of what is shown here, and nothing is approved without that click.
 */
export function ConnectorReviewDrawer({
  projectId,
  connectorId,
  canAct,
  onClose,
  onChanged,
}: ConnectorReviewDrawerProps) {
  const [review, setReview] = useState<ConnectorReview | null>(null);
  const [problem, setProblem] = useState<string | null>(null);
  const [changed, setChanged] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = useCallback(
    async (id: number) => {
      try {
        setReview(await apiRequest<ConnectorReview>(reviewCompanyProjectApiConnectorPath(projectId, id)));
      } catch (error) {
        setProblem(failure(error));
      }
    },
    [projectId],
  );

  useEffect(() => {
    setReview(null);
    setProblem(null);
    setChanged(false);
    if (connectorId !== null) void load(connectorId);
  }, [connectorId, load]);

  const connector = review?.connector ?? null;
  const waitingOperations = (review?.operations ?? []).filter((operation) => operation.reviewState === 'waiting');
  const connectorWaiting = connector?.reviewState === 'waiting';
  const nothingToDecide = !connectorWaiting && waitingOperations.length === 0;

  const send = async (path: string, body: unknown) => {
    if (!connector) return;
    setBusy(true);
    setProblem(null);
    try {
      await apiRequest(path, { method: 'POST', headers: JSON_HEADERS, body: JSON.stringify(body) });
      onChanged();
      onClose();
    } catch (error) {
      if (isContentChanged(error)) {
        setChanged(true);
        await load(connector.id);
      } else {
        setProblem(failure(error));
      }
    } finally {
      setBusy(false);
    }
  };

  const approve = () => {
    if (!connector) return;
    void send(approveCompanyProjectApiConnectorPath(projectId, connector.id), {
      expectedDigest: connector.reviewDigest,
      operationDigests: Object.fromEntries(
        waitingOperations.map((operation) => [String(operation.id), operation.reviewDigest]),
      ),
    });
  };

  const reject = () => {
    if (!connector) return;
    void send(rejectCompanyProjectApiConnectorPath(projectId, connector.id), {
      operationIds: connectorWaiting ? undefined : waitingOperations.map((operation) => operation.id),
    });
  };

  const approveLabel = connectorWaiting
    ? 'Approve and enable'
    : `Approve ${waitingOperations.length} ${waitingOperations.length === 1 ? 'operation' : 'operations'}`;

  return (
    <ResourceDrawer
      opened={connectorId !== null}
      onClose={onClose}
      title={connector ? `Review: ${connector.name}` : 'Review a connector'}
      footer={
        canAct && connector && !nothingToDecide ? (
          <Group grow>
            <Button variant="default" disabled={busy} onClick={reject}>
              Reject
            </Button>
            <Button loading={busy} onClick={approve}>
              {approveLabel}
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
        {!review && !problem && <Loader size="sm" aria-label="Loading the connector" />}
        {review && connector && (
          <>
            <Stack gap={2}>
              <Text fz={14} fw={600}>
                {plainLine(connector.name, 120)}
              </Text>
              <Text fz={12} c="dimmed">
                {STATE_TEXT[connector.reviewState]}
              </Text>
              <Text fz={12} c="dimmed">
                {proposedBy(connector.origin, null, null)}
              </Text>
              {review.packageSource && (
                <Text fz={12} c="dimmed">
                  {packageLine(review.packageSource)}
                </Text>
              )}
              {connector.description && <Text fz={13}>{plainLine(connector.description, 500)}</Text>}
            </Stack>

            <ReviewSection title="Sent with every call">
              <Text
                fz={13}
                ff="monospace"
                style={{ wordBreak: 'break-all' }}
              >{`Address: ${plainLine(connector.baseUrl, 300)}`}</Text>
              <Text fz={13}>{`Authentication: ${AUTH_LABELS[connector.authType]}`}</Text>
              {connector.authType === 'oauth2' &&
                oauthLines(connector).map((line) => (
                  <Text key={line} fz={13} style={{ wordBreak: 'break-all' }}>
                    {line}
                  </Text>
                ))}
              {typeof connector.authConfig.header_name === 'string' && (
                <Text
                  fz={13}
                >{`The secret goes in the header: ${plainLine(connector.authConfig.header_name, 80)}`}</Text>
              )}
              {typeof connector.authConfig.query_param === 'string' && (
                <Text
                  fz={13}
                >{`The secret goes in the query parameter: ${plainLine(connector.authConfig.query_param, 80)}`}</Text>
              )}
              {Object.entries(connector.defaultHeaders).length === 0 ? (
                <Text fz={13}>No other headers.</Text>
              ) : (
                Object.entries(connector.defaultHeaders).map(([name, value]) => (
                  <Text key={name} fz={13} ff="monospace" style={{ wordBreak: 'break-all' }}>
                    {`Header ${plainLine(name, 80)}: ${plainLine(value, 200)}`}
                  </Text>
                ))
              )}
            </ReviewSection>

            <ReviewSection title="Which secret goes where">
              <SecretLines bindings={review.secretBindings} />
            </ReviewSection>

            <ReviewSection title={`Operations (${review.operations.length})`}>
              {review.operations.length === 0 && <Text fz={13}>None.</Text>}
              <Stack gap="sm">
                {review.operations.map((operation) => (
                  <Stack key={operation.id} gap={2}>
                    <CallLine
                      method={operation.httpMethod}
                      path={plainLine(operation.path, 300)}
                      host={plainLine(review.host, 200)}
                    />
                    <Text fz={13}>{plainLine(operation.name, 120)}</Text>
                    {operation.summary && (
                      <Text fz={12} c="dimmed">
                        {plainLine(operation.summary)}
                      </Text>
                    )}
                    {operation.description && (
                      <Text fz={12} c="dimmed">
                        {plainLine(operation.description, 500)}
                      </Text>
                    )}
                    <EffectLine effect={operation.effect} />
                    {paginationLine(operation) && <Text fz={12}>{paginationLine(operation)}</Text>}
                    {imageOutputLine(operation) && <Text fz={12}>{imageOutputLine(operation)}</Text>}
                    {asyncLines(operation).map((line) => (
                      <Text key={line} fz={12}>
                        {line}
                      </Text>
                    ))}
                    {operation.async?.resultHosts.map((host) => (
                      <Text key={host} fz={12}>
                        {`Fetches results from ${plainLine(host, 200)}`}
                      </Text>
                    ))}
                    <Text fz={12} c="dimmed">
                      {operation.costCents == null
                        ? 'No cost recorded.'
                        : `Counted as ${formatCostCents(operation.costCents)} per call.`}
                    </Text>
                    {unitCostLine(operation) && (
                      <Text fz={12} c="dimmed">
                        {unitCostLine(operation)}
                      </Text>
                    )}
                    {schemaSummary(operation.inputSchema).length > 0 && (
                      <Text fz={12} ff="monospace" style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}>
                        {`Takes: ${schemaSummary(operation.inputSchema).join('; ')}`}
                      </Text>
                    )}
                    <Text fz={12} c="dimmed">
                      {STATE_TEXT[operation.reviewState]}
                    </Text>
                  </Stack>
                ))}
              </Stack>
            </ReviewSection>

            <ReviewSection title={`Blocks (${review.blocks.length})`}>
              {review.blocks.length === 0 ? (
                <Text fz={13}>No blocks use this connector yet.</Text>
              ) : (
                <>
                  {review.blocks.map((block) => (
                    <Text
                      key={block.id}
                      fz={13}
                    >{`${plainLine(block.label, 120)} (${plainLine(block.key, 120)}): ${STATE_TEXT[block.reviewState].toLowerCase()}`}</Text>
                  ))}
                  <Text fz={12} c="dimmed">
                    Blocks are reviewed separately, on the Blocks tab.
                  </Text>
                </>
              )}
            </ReviewSection>

            <AdvancedJson
              label="Advanced: the operations as written"
              value={review.operations.map(
                ({ name, httpMethod, path, inputSchema, asyncConfig, paginationConfig, responseFiles }) => ({
                  name,
                  httpMethod,
                  path,
                  inputSchema,
                  ...(asyncConfig ? { asyncConfig } : {}),
                  ...(paginationConfig ? { paginationConfig } : {}),
                  ...(responseFiles ? { responseFiles } : {}),
                }),
              )}
            />
          </>
        )}
      </Stack>
    </ResourceDrawer>
  );
}
