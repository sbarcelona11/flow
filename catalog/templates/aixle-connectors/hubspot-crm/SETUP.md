# Setup: HubSpot CRM

> **Not verified against the live service.** Check the "To verify" list below with a test account before using it on real data.

## 1. Create the OAuth app at the provider

1. In a HubSpot developer account, create an app (a public app, or a legacy/private-distribution app as your HubSpot plan allows).
2. On the app's **Auth** tab, add the redirect URL Flow shows on the connector page (`https://<your Flow address>/oauth/callback`), and the scopes `oauth`, `crm.objects.contacts.read`, `crm.objects.contacts.write`, `crm.objects.companies.read` and `crm.objects.deals.read`.
3. Keep the app's client ID and client secret.
4. The HubSpot user who connects must be allowed to install apps in the portal (account) you want to read.

The redirect URI is the same for every OAuth connector of your Flow installation: `https://<your Flow address>/oauth/callback`. The connector page
shows the exact value; copy it from there.

## 2. Secrets

The package asks for two secrets when you install it. Type the values, or pick existing Config Items that hold them:

- `HUBSPOT_CLIENT_ID`: Client ID of your HubSpot app (Auth tab).
- `HUBSPOT_CLIENT_SECRET`: Client secret of the same HubSpot app.

Never put these values in a workflow, a step or a file.

## 3. Install and connect

1. **Templates** > HubSpot CRM > **Install**, into a project. The install page lists the hosts the package calls,
   which secret goes to which host and each operation's effect.
2. **Install for review** leaves the connector, its operations and its blocks switched off until someone approves them
   on the install's checklist; **Install and enable** approves them as you.
3. Open **HubSpot CRM** under **Connectors > REST APIs** and press **Connect**. Sign in at the provider and accept the
   scopes (`oauth`, `crm.objects.contacts.read`, `crm.objects.contacts.write`, `crm.objects.companies.read`, `crm.objects.deals.read`). The connector then shows **Connected**.
4. Add the blocks to a workflow from the Blocks panel.

## To verify

Run these with a test account, following docs/operations/rest-connector-acceptance.md in the Flow repository, and
record the results before calling this package verified:

- [ ] Token URL `https://api.hubapi.com/oauth/v1/token` (HubSpot also documents a newer `/oauth/v3/token`) and authorization URL `https://app.hubspot.com/oauth/authorize`, including for EU-hosted portals.
- [ ] Whether the `oauth` scope is still required for your app type, and whether HubSpot accepts the PKCE parameters Flow sends.
- [ ] HubSpot access tokens last 30 minutes: the connection still works after that (refresh).
- [ ] `list_contacts` follows `paging.next.after` and stops at the last page.
- [ ] `create_contact` with an existing email fails the step with HubSpot's 409 message.
- [ ] The token never appears in a step output, an error or the logs (acceptance checklist section 5).
