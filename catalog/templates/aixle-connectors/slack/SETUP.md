# Setup: Slack

> **Not verified against the live service.** Check the "To verify" list below with a test account before using it on real data.

## 1. Create the OAuth app at the provider

1. At [api.slack.com/apps](https://api.slack.com/apps), **Create New App > From scratch**, in your workspace.
2. **OAuth & Permissions > Redirect URLs**: add the redirect URI Flow shows on the connector page (`https://<your Flow address>/oauth/callback`).
3. **OAuth & Permissions > Scopes > Bot Token Scopes**: add `chat:write`, `channels:read`, `channels:history` and `users:read`.
4. Leave **token rotation** off (Flow then keeps the bot token, which does not expire).
5. **Basic Information > App Credentials**: keep the client ID and client secret.
6. After connecting, invite the bot to each channel it posts to or reads (`/invite @your-app`).

The redirect URI is the same for every OAuth connector of your Flow installation: `https://<your Flow address>/oauth/callback`. The connector page
shows the exact value; copy it from there.

## 2. Secrets

The package asks for two secrets when you install it. Type the values, or pick existing Config Items that hold them:

- `SLACK_CLIENT_ID`: Client ID of your Slack app (Basic Information > App Credentials).
- `SLACK_CLIENT_SECRET`: Client secret of the same Slack app.

Never put these values in a workflow, a step or a file.

## 3. Install and connect

1. **Templates** > Slack > **Install**, into a project. The install page lists the hosts the package calls,
   which secret goes to which host and each operation's effect.
2. **Install for review** leaves the connector, its operations and its blocks switched off until someone approves them
   on the install's checklist; **Install and enable** approves them as you.
3. Open **Slack** under **Connectors > REST APIs** and press **Connect**. Sign in at the provider and accept the
   scopes (`chat:write`, `channels:read`, `channels:history`, `users:read`). The connector then shows **Connected**.
4. Add the blocks to a workflow from the Blocks panel.

## To verify

Run these with a test account, following docs/operations/rest-connector-acceptance.md in the Flow repository, and
record the results before calling this package verified:

- [ ] Slack's `oauth.v2.access` answer carries the bot token at the top level (`access_token`, `token_type: bot`); Flow stores that token. A user-token scope set would not work.
- [ ] Slack accepts the PKCE parameters Flow sends on the authorization request, and the comma-separated scope list.
- [ ] With token rotation on, the refresh works; with it off, the token never expires.
- [ ] `list_channels` and `list_users` follow `response_metadata.next_cursor` and stop on an empty cursor.
- [ ] A refused call (`ok: false`) shows its `error` in the step output.
- [ ] The token never appears in a step output, an error or the logs (acceptance checklist section 5).
