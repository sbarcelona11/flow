import { Alert, Button, CopyButton, Group, Stack, Text } from '@mantine/core';
import { useState } from 'react';

import type { ApiConnector } from '@/types/generated';

import { apiRequest } from 'shared/lib/apiFetch';
import { formatDateTime } from 'shared/lib/formatDate';
import { postNavigate } from 'shared/lib/postNavigate';
import { oauthApiConnectorConnectPath, oauthTestCompanyProjectApiConnectorPath } from 'shared/routes';

import type { OauthFlow } from './oauthDraft';

interface OauthConnectionPanelProps {
  projectId: number;
  connectorId: number;
  flow: OauthFlow;
  status: ApiConnector['oauthConnection'];
  redirectUri: string;
  /** Where the provider's consent page sends the person back to. */
  returnTo: string;
}

interface TestAnswer {
  ok: boolean;
  expires_at?: string | null;
  error?: string;
}

function stateLine(status: NonNullable<ApiConnector['oauthConnection']>): string {
  switch (status.state) {
    case 'connected':
      return status.connectedBy ? `Connected as ${status.connectedBy.name}` : 'Connected';
    case 'expired':
      return 'The connection expired';
    case 'error':
      return 'Needs reconnecting';
    default:
      return 'Not connected';
  }
}

/** Whether the connector may call its API yet, and the one action that changes that. */
export function OauthConnectionPanel({
  projectId,
  connectorId,
  flow,
  status,
  redirectUri,
  returnTo,
}: OauthConnectionPanelProps) {
  const [testing, setTesting] = useState(false);
  const [tested, setTested] = useState<TestAnswer | null>(null);
  const code = flow === 'authorization_code';
  const state = status?.state ?? 'not_connected';
  const connected = state === 'connected';

  const test = async () => {
    setTesting(true);
    setTested(null);
    try {
      setTested(
        await apiRequest<TestAnswer>(oauthTestCompanyProjectApiConnectorPath(projectId, connectorId), {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: '{}',
        }),
      );
    } catch (error) {
      setTested({ ok: false, error: error instanceof Error ? error.message : 'The test did not run.' });
    } finally {
      setTesting(false);
    }
  };

  return (
    <Stack gap="xs" role="region" aria-label="Sign-in connection">
      <Text fz={14} fw={500}>
        {status ? stateLine(status) : 'Not connected'}
      </Text>
      {status?.expiresAt && connected && (
        <Text fz={12} c="dimmed">{`Expires ${formatDateTime(status.expiresAt)}`}</Text>
      )}
      {status?.lastError && state !== 'connected' && (
        <Alert color="red" variant="light" title="The last attempt failed">
          {status.lastError}
        </Alert>
      )}
      {code && redirectUri !== '' && (
        <Group gap="xs" wrap="nowrap" align="center">
          <Text fz={12} c="dimmed" style={{ wordBreak: 'break-all' }}>
            {`Redirect URI to register at the provider: ${redirectUri}`}
          </Text>
          <CopyButton value={redirectUri}>
            {({ copied, copy }) => (
              <Button size="compact-xs" variant="subtle" onClick={copy} aria-label="Copy redirect URI">
                {copied ? 'Copied' : 'Copy'}
              </Button>
            )}
          </CopyButton>
        </Group>
      )}
      {code ? (
        <Group>
          <Button
            variant={connected ? 'default' : 'filled'}
            onClick={() => postNavigate(oauthApiConnectorConnectPath(connectorId), { return_to: returnTo })}
          >
            {state === 'not_connected' ? 'Connect' : 'Reconnect'}
          </Button>
        </Group>
      ) : (
        <Group>
          <Button variant="default" loading={testing} onClick={test}>
            Test
          </Button>
        </Group>
      )}
      {tested?.ok && (
        <Text fz={13} role="status">
          {tested.expires_at ? `Got a token. It expires ${formatDateTime(tested.expires_at)}.` : 'Got a token.'}
        </Text>
      )}
      {tested && !tested.ok && (
        <Text fz={13} c="red" role="alert">
          {tested.error ?? 'The test did not run.'}
        </Text>
      )}
    </Stack>
  );
}
