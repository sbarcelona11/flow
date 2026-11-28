# Setup: Google Analytics 4

> **Not verified against the live service.** Check the "To verify" list below with a test account before using it on real data.

## 1. Create the OAuth app at the provider

1. In the [Google Cloud console](https://console.cloud.google.com/), pick or create a project.
2. **APIs & Services > Library**: enable the **Google Analytics Data API**.
3. **APIs & Services > OAuth consent screen**: set it up (Internal for a Workspace organisation, or External with your account as a test user) and add the scope `https://www.googleapis.com/auth/analytics.readonly`.
4. **APIs & Services > Credentials > Create credentials > OAuth client ID**, type **Web application**. Under **Authorized redirect URIs** add the redirect URI Flow shows on the connector page (`https://<your Flow address>/oauth/callback`). Keep the client ID and client secret.
5. The Google account that connects must have at least Viewer access to the GA4 property.

The redirect URI is the same for every OAuth connector of your Flow installation: `https://<your Flow address>/oauth/callback`. The connector page
shows the exact value; copy it from there.

## 2. Secrets

The package asks for two secrets when you install it. Type the values, or pick existing Config Items that hold them:

- `GOOGLE_CLIENT_ID`: OAuth client ID of a Google Cloud OAuth client (type Web application).
- `GOOGLE_CLIENT_SECRET`: OAuth client secret of the same Google Cloud OAuth client.

Never put these values in a workflow, a step or a file.

## 3. Install and connect

1. **Templates** > Google Analytics 4 > **Install**, into a project. The install page lists the hosts the package calls,
   which secret goes to which host and each operation's effect.
2. **Install for review** leaves the connector, its operations and its blocks switched off until someone approves them
   on the install's checklist; **Install and enable** approves them as you.
3. Open **Google Analytics 4** under **Connectors > REST APIs** and press **Connect**. Sign in at the provider and accept the
   scopes (`https://www.googleapis.com/auth/analytics.readonly`). The connector then shows **Connected**.
4. Add the blocks to a workflow from the Blocks panel.

## To verify

Run these with a test account, following docs/operations/rest-connector-acceptance.md in the Flow repository, and
record the results before calling this package verified:

- [ ] Base URL `https://analyticsdata.googleapis.com/v1beta` and the paths `/properties/{id}:runReport`, `/properties/{id}:runRealtimeReport` and `/properties/{id}/metadata` answer as documented (Flow escapes nothing in the `:runReport` suffix).
- [ ] Google's token endpoint accepts the PKCE code verifier Flow sends with the client secret in the request body, and returns a refresh token with `access_type=offline` and `prompt=consent`.
- [ ] The connection still works after the access token expires (one hour).
- [ ] `run_report` with `limit` and `offset`: the second page continues where the first stopped; rowCount is as expected.
- [ ] An error (wrong property id, missing access) fails the step with Google's message.
- [ ] The token never appears in a step output, an error or the logs (acceptance checklist section 5).
