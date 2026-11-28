# Setup: Google Drive and Docs

> **Not verified against the live service.** Check the "To verify" list below with a test account before using it on real data.

## 1. Create the OAuth app at the provider

1. In the [Google Cloud console](https://console.cloud.google.com/), pick or create a project.
2. **APIs & Services > Library**: enable the **Google Drive API** and the **Google Docs API**.
3. **APIs & Services > OAuth consent screen**: add the scopes `https://www.googleapis.com/auth/drive.readonly`, `https://www.googleapis.com/auth/drive.file` and `https://www.googleapis.com/auth/documents`. `drive.readonly` is a restricted scope: an External app used beyond test users needs Google's verification; an Internal app (Workspace) does not.
4. **APIs & Services > Credentials > Create credentials > OAuth client ID**, type **Web application**, with the redirect URI Flow shows on the connector pages (`https://<your Flow address>/oauth/callback`; the same for both connectors).
5. Connect **both** connectors (Google Drive and Google Docs) after installing; each asks for its own consent.

The redirect URI is the same for every OAuth connector of your Flow installation: `https://<your Flow address>/oauth/callback`. The connector page
shows the exact value; copy it from there.

## 2. Secrets

The package asks for two secrets when you install it. Type the values, or pick existing Config Items that hold them:

- `GOOGLE_CLIENT_ID`: OAuth client ID of a Google Cloud OAuth client (type Web application).
- `GOOGLE_CLIENT_SECRET`: OAuth client secret of the same Google Cloud OAuth client.

Never put these values in a workflow, a step or a file.

## 3. Install and connect

1. **Templates** > Google Drive and Docs > **Install**, into a project. The install page lists the hosts the package calls,
   which secret goes to which host and each operation's effect.
2. **Install for review** leaves the connector, its operations and its blocks switched off until someone approves them
   on the install's checklist; **Install and enable** approves them as you.
3. Open **Google Drive** and **Google Docs** under **Connectors > REST APIs** and press **Connect**. Sign in at the provider and accept the
   scopes (`https://www.googleapis.com/auth/drive.readonly`, `https://www.googleapis.com/auth/drive.file`, `https://www.googleapis.com/auth/documents`). The connector then shows **Connected**.
4. Add the blocks to a workflow from the Blocks panel.

## To verify

Run these with a test account, following docs/operations/rest-connector-acceptance.md in the Flow repository, and
record the results before calling this package verified:

- [ ] Drive base URL `https://www.googleapis.com/drive/v3` and Docs base URL `https://docs.googleapis.com/v1`; `/documents/{id}:batchUpdate` with the colon suffix.
- [ ] Scopes: whether `drive.readonly` plus `drive.file` is the right pair for your pilots, or `drive.file` alone (no restricted-scope verification, but list_files then sees only files this app created or opened).
- [ ] `list_files` follows `nextPageToken` across pages and stops at the last page.
- [ ] `create_file` with a parent folder and `supportsAllDrives` on a shared drive.
- [ ] Refresh: both connections still work after the access token expires.
- [ ] The token never appears in a step output, an error or the logs (acceptance checklist section 5).
