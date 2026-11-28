# Setup: Google Search Console

> **Not verified against the live service.** Check the "To verify" list below with a test account before using it on real data.

## 1. Create the OAuth app at the provider

1. In the [Google Cloud console](https://console.cloud.google.com/), pick or create a project (the same one as for other Google packages is fine: they share the GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET items).
2. **APIs & Services > Library**: enable the **Google Search Console API**.
3. **APIs & Services > OAuth consent screen**: add the scope `https://www.googleapis.com/auth/webmasters.readonly`.
4. **APIs & Services > Credentials > Create credentials > OAuth client ID**, type **Web application**, with the redirect URI Flow shows on the connector page (`https://<your Flow address>/oauth/callback`) under **Authorized redirect URIs**.
5. The Google account that connects must be a user (any permission) of the Search Console properties you want to read.

The redirect URI is the same for every OAuth connector of your Flow installation: `https://<your Flow address>/oauth/callback`. The connector page
shows the exact value; copy it from there.

## 2. Secrets

The package asks for two secrets when you install it. Type the values, or pick existing Config Items that hold them:

- `GOOGLE_CLIENT_ID`: OAuth client ID of a Google Cloud OAuth client (type Web application).
- `GOOGLE_CLIENT_SECRET`: OAuth client secret of the same Google Cloud OAuth client.

Never put these values in a workflow, a step or a file.

## 3. Install and connect

1. **Templates** > Google Search Console > **Install**, into a project. The install page lists the hosts the package calls,
   which secret goes to which host and each operation's effect.
2. **Install for review** leaves the connector, its operations and its blocks switched off until someone approves them
   on the install's checklist; **Install and enable** approves them as you.
3. Open **Google Search Console** under **Connectors > REST APIs** and press **Connect**. Sign in at the provider and accept the
   scopes (`https://www.googleapis.com/auth/webmasters.readonly`). The connector then shows **Connected**.
4. Add the blocks to a workflow from the Blocks panel.

## To verify

Run these with a test account, following docs/operations/rest-connector-acceptance.md in the Flow repository, and
record the results before calling this package verified:

- [ ] Base URL: `https://www.googleapis.com/webmasters/v3` is the documented one; Google also serves the same paths at `https://searchconsole.googleapis.com/webmasters/v3`. Confirm the first answers with an OAuth token.
- [ ] A site URL in the path, escaped by Flow (`https%3A%2F%2Fwww.example.com%2F` and `sc-domain%3Aexample.com`), is accepted.
- [ ] `query_search_analytics` with `rowLimit` and `startRow` pages as documented; `hour` and `hourly_all` are accepted for your property.
- [ ] Refresh: the connection still works after the access token expires.
- [ ] The token never appears in a step output, an error or the logs (acceptance checklist section 5).
