import { ActionIcon, Button, Group, Select, Stack, TagsInput, Text, TextInput } from '@mantine/core';
import { IconPlus, IconTrash } from '@tabler/icons-react';
import { useState } from 'react';

import { type OauthDraft, type OauthFlow, type OauthItemField } from './oauthDraft';

const FLOWS: { value: OauthFlow; label: string }[] = [
  { value: 'authorization_code', label: 'Authorization code (a person signs in)' },
  { value: 'client_credentials', label: 'Client credentials (the service signs in as itself)' },
];

interface OauthFieldsProps {
  value: OauthDraft;
  onChange: (patch: Partial<OauthDraft>) => void;
  configItemNames: string[];
  /** What the picker calls a stored secret: "secret" in the wizard, "Config Item" on the connector page. */
  itemNoun: string;
  redirectUri: string;
  disabled?: boolean;
  onAddSecret?: (field: OauthItemField) => void;
  error?: string;
}

interface ParamRow {
  name: string;
  value: string;
}

function ExtraParams({
  value,
  onChange,
  disabled,
}: {
  value: Record<string, string>;
  onChange: (next: Record<string, string>) => void;
  disabled?: boolean;
}) {
  const [rows, setRows] = useState<ParamRow[]>(Object.entries(value).map(([name, text]) => ({ name, value: text })));

  const update = (next: ParamRow[]) => {
    setRows(next);
    onChange(
      Object.fromEntries(next.filter((row) => row.name.trim() !== '').map((row) => [row.name.trim(), row.value])),
    );
  };

  return (
    <Stack gap={6}>
      <Text fz={14} fw={500}>
        Extra sign-in parameters
      </Text>
      <Text fz={12} c="dimmed">
        Sent to the authorization URL, such as access_type=offline. Not for secrets.
      </Text>
      {rows.map((row, index) => (
        <Group key={index} gap="xs" wrap="nowrap">
          <TextInput
            aria-label={`Sign-in parameter ${index + 1} name`}
            placeholder="access_type"
            value={row.name}
            onChange={(e) =>
              update(rows.map((current, i) => (i === index ? { ...current, name: e.currentTarget.value } : current)))
            }
            disabled={disabled}
            style={{ flex: 1 }}
          />
          <TextInput
            aria-label={`Sign-in parameter ${index + 1} value`}
            placeholder="offline"
            value={row.value}
            onChange={(e) =>
              update(rows.map((current, i) => (i === index ? { ...current, value: e.currentTarget.value } : current)))
            }
            disabled={disabled}
            style={{ flex: 1 }}
          />
          <ActionIcon
            variant="subtle"
            color="red"
            aria-label={`Remove sign-in parameter ${index + 1}`}
            disabled={disabled}
            onClick={() => update(rows.filter((_, i) => i !== index))}
          >
            <IconTrash size={16} />
          </ActionIcon>
        </Group>
      ))}
      <Group>
        <Button
          size="compact-sm"
          variant="subtle"
          leftSection={<IconPlus size={14} />}
          disabled={disabled}
          onClick={() => setRows([...rows, { name: '', value: '' }])}
        >
          Add parameter
        </Button>
      </Group>
    </Stack>
  );
}

/** The sign-in settings of an OAuth 2.0 connector. Secrets are only ever picked by name. */
export function OauthFields({
  value,
  onChange,
  configItemNames,
  itemNoun,
  redirectUri,
  disabled,
  onAddSecret,
  error,
}: OauthFieldsProps) {
  const code = value.flow === 'authorization_code';

  const itemSelect = (field: OauthItemField, label: string, description?: string) => (
    <Group gap="xs" align="flex-end" wrap="nowrap">
      <Select
        label={label}
        description={description}
        placeholder={`Choose a ${itemNoun}`}
        data={configItemNames}
        value={value[field] || null}
        onChange={(next) => onChange({ [field]: next ?? '' })}
        disabled={disabled}
        searchable
        style={{ flex: 1 }}
      />
      {onAddSecret && (
        <Button variant="light" disabled={disabled} onClick={() => onAddSecret(field)}>
          Add a secret
        </Button>
      )}
    </Group>
  );

  return (
    <Stack gap="md">
      <Select
        label="Flow"
        data={FLOWS}
        value={value.flow}
        onChange={(next) => next && onChange({ flow: next as OauthFlow })}
        allowDeselect={false}
        disabled={disabled}
        error={error}
      />
      <TextInput
        label="Token URL"
        description="https only. Where Flow exchanges the sign-in for an access token."
        placeholder="https://auth.example.com/oauth/token"
        value={value.tokenUrl}
        onChange={(e) => onChange({ tokenUrl: e.currentTarget.value })}
        disabled={disabled}
      />
      {code && (
        <TextInput
          label="Authorization URL"
          description="https only. Where the person is sent to approve access."
          placeholder="https://auth.example.com/oauth/authorize"
          value={value.authorizationUrl}
          onChange={(e) => onChange({ authorizationUrl: e.currentTarget.value })}
          disabled={disabled}
        />
      )}
      <TagsInput
        label="Scopes"
        description="Press Enter after each scope."
        value={value.scopes}
        onChange={(scopes) => onChange({ scopes })}
        disabled={disabled}
      />
      {itemSelect('clientIdItem', 'Client ID')}
      {itemSelect(
        'clientSecretItem',
        'Client secret',
        code && value.tokenAuth !== 'basic' ? 'Optional when the provider takes the client ID alone.' : undefined,
      )}
      <Select
        label="Send the client with the token request"
        data={[
          { value: 'body', label: 'In the request body' },
          { value: 'basic', label: 'As HTTP Basic' },
        ]}
        value={value.tokenAuth}
        onChange={(next) => next && onChange({ tokenAuth: next as OauthDraft['tokenAuth'] })}
        allowDeselect={false}
        disabled={disabled}
      />
      <Select
        label="Scope separator"
        data={[
          { value: ' ', label: 'Space' },
          { value: ',', label: 'Comma' },
        ]}
        value={value.scopeSeparator}
        onChange={(next) => next && onChange({ scopeSeparator: next as OauthDraft['scopeSeparator'] })}
        allowDeselect={false}
        disabled={disabled}
      />
      {code && (
        <ExtraParams
          value={value.extraAuthorizeParams}
          onChange={(extraAuthorizeParams) => onChange({ extraAuthorizeParams })}
          disabled={disabled}
        />
      )}
      {code && redirectUri !== '' && (
        <Text fz={12} c="dimmed" style={{ wordBreak: 'break-all' }}>
          {`Register this redirect URI in the provider's app: ${redirectUri}`}
        </Text>
      )}
    </Stack>
  );
}
