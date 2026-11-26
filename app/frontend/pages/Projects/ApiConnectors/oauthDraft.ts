import type { FormDataConvertible } from '@inertiajs/core';

import type { ApiConnector } from '@/types/generated';

export type OauthFlow = 'authorization_code' | 'client_credentials';

export interface OauthDraft {
  flow: OauthFlow;
  tokenUrl: string;
  authorizationUrl: string;
  scopes: string[];
  clientIdItem: string;
  clientSecretItem: string;
  tokenAuth: 'body' | 'basic';
  scopeSeparator: ' ' | ',';
  extraAuthorizeParams: Record<string, string>;
}

export type OauthItemField = 'clientIdItem' | 'clientSecretItem';

export const EMPTY_OAUTH: OauthDraft = {
  flow: 'authorization_code',
  tokenUrl: '',
  authorizationUrl: '',
  scopes: [],
  clientIdItem: '',
  clientSecretItem: '',
  tokenAuth: 'body',
  scopeSeparator: ' ',
  extraAuthorizeParams: {},
};

const text = (value: unknown): string => (typeof value === 'string' ? value : '');

/** What a stored connector says, as the fields the form edits; anything missing or of the wrong shape is empty. */
export function oauthFromConfig(config: ApiConnector['authConfig'] | undefined): OauthDraft {
  const stored = config ?? {};
  const scopes = Array.isArray(stored.scopes) ? stored.scopes.filter((scope) => typeof scope === 'string') : [];
  const params =
    stored.extra_authorize_params &&
    typeof stored.extra_authorize_params === 'object' &&
    !Array.isArray(stored.extra_authorize_params)
      ? Object.fromEntries(
          Object.entries(stored.extra_authorize_params).filter(([, value]) => typeof value === 'string'),
        )
      : {};
  return {
    flow: stored.flow === 'client_credentials' ? 'client_credentials' : 'authorization_code',
    tokenUrl: text(stored.token_url),
    authorizationUrl: text(stored.authorization_url),
    scopes,
    clientIdItem: text(stored.client_id_item),
    clientSecretItem: text(stored.client_secret_item),
    tokenAuth: stored.token_auth === 'basic' ? 'basic' : 'body',
    scopeSeparator: stored.scope_separator === ',' ? ',' : ' ',
    extraAuthorizeParams: params as Record<string, string>,
  };
}

/** The client secret is optional for a code flow that sends the client id in the body. */
export const needsClientSecret = (draft: OauthDraft): boolean =>
  draft.flow === 'client_credentials' || draft.tokenAuth === 'basic';

/** The `auth_config` the server stores: Config Item names and sign-in settings, never a secret value. */
export function oauthAuthConfig(draft: OauthDraft): Record<string, FormDataConvertible> {
  const code = draft.flow === 'authorization_code';
  const params = Object.fromEntries(
    Object.entries(draft.extraAuthorizeParams)
      .map(([name, value]): [string, string] => [name.trim(), value])
      .filter(([name]) => name !== ''),
  );
  return {
    flow: draft.flow,
    token_url: draft.tokenUrl.trim(),
    ...(code ? { authorization_url: draft.authorizationUrl.trim() } : {}),
    scopes: draft.scopes,
    client_id_item: draft.clientIdItem,
    ...(draft.clientSecretItem !== '' ? { client_secret_item: draft.clientSecretItem } : {}),
    token_auth: draft.tokenAuth,
    scope_separator: draft.scopeSeparator,
    ...(code && Object.keys(params).length > 0 ? { extra_authorize_params: params } : {}),
  };
}
