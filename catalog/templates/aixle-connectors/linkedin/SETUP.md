# Setup: LinkedIn

> **Not verified against the live service.** Check the "To verify" list below with a test account before using it on real data.

## 1. Create the OAuth app at the provider

1. In the [LinkedIn developer portal](https://www.linkedin.com/developers/apps), create an app tied to a LinkedIn page you administer.
2. On **Products**, add **Sign In with LinkedIn using OpenID Connect** and **Share on LinkedIn**.
3. On **Auth**, under **Authorized redirect URLs for your app**, add the redirect URI Flow shows on the connector page (`https://<your Flow address>/oauth/callback`), exactly as shown.
4. Keep the client ID and the primary client secret. The scopes are `openid`, `profile`, `email` and `w_member_social`.

The redirect URI is the same for every OAuth connector of your Flow installation: `https://<your Flow address>/oauth/callback`. The connector page
shows the exact value; copy it from there.

## 2. Secrets

The package asks for two secrets when you install it. Type the values, or pick existing Config Items that hold them:

- `LINKEDIN_CLIENT_ID`: Client ID of your LinkedIn app (Auth tab).
- `LINKEDIN_CLIENT_SECRET`: Primary client secret of the same LinkedIn app.

Never put these values in a workflow, a step or a file.

## 3. Install and connect

1. **Templates** > LinkedIn > **Install**, into a project. The install page lists the hosts the package calls,
   which secret goes to which host and each operation's effect.
2. **Install for review** leaves the connector, its operations and its blocks switched off until someone approves them
   on the install's checklist; **Install and enable** approves them as you.
3. Open **LinkedIn** under **Connectors > REST APIs** and press **Connect**. Sign in at the provider and accept the
   scopes (`openid`, `profile`, `email`, `w_member_social`). The connector then shows **Connected**.
4. Add the blocks to a workflow from the Blocks panel.

## To verify

Run these with a test account, following docs/operations/rest-connector-acceptance.md in the Flow repository, and
record the results before calling this package verified:

- [ ] `LinkedIn-Version: 202610` is an active version on the day you install (LinkedIn answers 426 for a retired one); pick the newest listed in LinkedIn's Posts API docs if not.
- [ ] `GET /v2/userinfo` answers with the versioned headers present (they are connector defaults, so every call sends them).
- [ ] LinkedIn accepts the PKCE parameters Flow sends on the authorization request (LinkedIn documents PKCE for native apps).
- [ ] Refresh tokens: standard apps get 60-day access tokens and no refresh token, so the connection must be renewed by pressing Connect again; check what the connector page says when it expires.
- [ ] `create_post` publishes as expected and returns 201; the step records it as done with an empty output.
- [ ] A `commentary` with reserved characters (parentheses, hashtags, mentions) publishes as written once escaped.
- [ ] Follow docs/operations/rest-connector-acceptance.md section 4.
- [ ] The token never appears in a step output, an error or the logs (acceptance checklist section 5).
