import { ActionIcon, Alert, Button, CopyButton, Group, Select, Stack, Text, TextInput, Tooltip } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { IconCheck, IconCopy } from '@tabler/icons-react';
import { useCallback, useEffect, useState } from 'react';

import type { AssetLink } from '@/types/generated';

import { apiFetch } from 'shared/lib/apiFetch';
import { formatDateTimeShort } from 'shared/lib/formatDate';
import { companyProjectAssetAssetLinkPath, companyProjectAssetAssetLinksPath } from 'shared/routes';

const LIFETIMES = [
  { value: '3600', label: '1 hour' },
  { value: '86400', label: '1 day' },
  { value: '604800', label: '7 days' },
];

interface TemporaryLinksProps {
  projectId: number;
  assetId: number;
}

interface ErrorBody {
  error?: string;
}

async function errorMessage(res: Response, fallback: string): Promise<string> {
  try {
    return ((await res.json()) as ErrorBody).error ?? fallback;
  } catch {
    return fallback;
  }
}

/**
 * Temporary public links to one file. The URL is returned by the server once, so it lives only in this component's
 * state until it is dismissed; the list never has it.
 */
export function TemporaryLinks({ projectId, assetId }: TemporaryLinksProps) {
  const [links, setLinks] = useState<AssetLink[] | null>(null);
  const [purpose, setPurpose] = useState('');
  const [lifetime, setLifetime] = useState('3600');
  const [created, setCreated] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try {
      const res = await apiFetch(companyProjectAssetAssetLinksPath(projectId, assetId));
      setLinks(res.ok ? ((await res.json()) as { links: AssetLink[] }).links : []);
    } catch {
      setLinks([]);
    }
  }, [projectId, assetId]);

  useEffect(() => {
    void load();
  }, [load]);

  const create = async () => {
    setBusy(true);
    try {
      const res = await apiFetch(companyProjectAssetAssetLinksPath(projectId, assetId), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ purpose: purpose.trim(), ttl_seconds: Number(lifetime) }),
      });
      if (!res.ok) {
        notifications.show({ message: await errorMessage(res, 'Failed to create the link'), color: 'red' });
        return;
      }
      const body = (await res.json()) as { link: AssetLink; url: string };
      setCreated(body.url);
      setPurpose('');
      setLinks((current) => [body.link, ...(current ?? [])]);
    } catch {
      notifications.show({ message: 'Failed to create the link', color: 'red' });
    } finally {
      setBusy(false);
    }
  };

  const revoke = async (link: AssetLink) => {
    try {
      const res = await apiFetch(companyProjectAssetAssetLinkPath(projectId, assetId, link.id), { method: 'DELETE' });
      if (!res.ok) {
        notifications.show({ message: await errorMessage(res, 'Failed to revoke the link'), color: 'red' });
        return;
      }
      setLinks((current) => (current ?? []).filter((entry) => entry.id !== link.id));
    } catch {
      notifications.show({ message: 'Failed to revoke the link', color: 'red' });
    }
  };

  return (
    <Stack gap="xs">
      <Text fw={600} fz={14}>
        Temporary links
      </Text>
      <Text fz={12} c="dimmed">
        Anyone with a link can download this file until it expires or you revoke it.
      </Text>

      {created && (
        <Alert color="yellow" variant="light" title="Copy the link now">
          <Group gap="xs" wrap="nowrap">
            <TextInput value={created} readOnly style={{ flex: 1 }} aria-label="New link" />
            <CopyButton value={created}>
              {({ copied, copy }) => (
                <Tooltip label={copied ? 'Copied' : 'Copy link'}>
                  <ActionIcon variant="default" size="lg" onClick={copy} aria-label="Copy link">
                    {copied ? <IconCheck size={16} /> : <IconCopy size={16} />}
                  </ActionIcon>
                </Tooltip>
              )}
            </CopyButton>
          </Group>
          <Group justify="space-between" mt="xs">
            <Text fz={12}>It is shown only now. If it is lost, revoke it and create another.</Text>
            <Button size="xs" variant="default" onClick={() => setCreated(null)}>
              Dismiss
            </Button>
          </Group>
        </Alert>
      )}

      <Group gap="xs" align="flex-end" wrap="nowrap">
        <TextInput
          label="Purpose"
          placeholder="Instagram post"
          value={purpose}
          maxLength={100}
          onChange={(event) => setPurpose(event.currentTarget.value)}
          style={{ flex: 1 }}
        />
        <Select
          label="Expires after"
          data={LIFETIMES}
          value={lifetime}
          allowDeselect={false}
          onChange={(value) => setLifetime(value ?? '3600')}
          w={130}
        />
        <Button onClick={() => void create()} loading={busy} disabled={purpose.trim() === ''}>
          Create link
        </Button>
      </Group>

      {links?.map((link) => (
        <Group key={link.id} justify="space-between" wrap="nowrap">
          <Stack gap={0} style={{ minWidth: 0 }}>
            <Text fz={13} truncate>
              {link.purpose}
            </Text>
            <Text fz={12} c="dimmed">
              Expires {formatDateTimeShort(link.expiresAt)} ·{' '}
              {link.fetchCount === 1 ? '1 fetch' : `${link.fetchCount} fetches`}
            </Text>
          </Stack>
          <Button size="xs" variant="default" color="red" onClick={() => void revoke(link)}>
            Revoke
          </Button>
        </Group>
      ))}
      {links?.length === 0 && (
        <Text fz={12} c="dimmed">
          No live links.
        </Text>
      )}
    </Stack>
  );
}
