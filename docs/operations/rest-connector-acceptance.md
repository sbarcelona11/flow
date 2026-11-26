# REST connector acceptance (manual, real APIs)

The automated suite proves OAuth2 and pagination against fakes (`FakeOauth2Provider`, WebMock). This checklist is the
part nobody can automate: a real provider, a real consent page, a real long list. Run it once per release that touches
`Rest::OauthTokens`, `Rest::OperationCaller` or `Rest::Pagination`, in a staging project with `workflow_action_steps` on.
Design: `docs/superpowers/specs/2026-11-26-automations-p10-connect-any-app-design.md`. How the pieces work:
`docs/design/oauth-implementation.md` and `docs/architecture/connector-transports.md`.

Never paste a token into this document, a ticket or a fixture. Use a throwaway account where the provider allows it.

## 1. The hours tracker with its API token

- [ ] Under **Secrets & Variables**, add the tracker's API token as a secret.
- [ ] **Connectors → REST APIs → Add a REST service**: its OpenAPI link, **Bearer token** (or **API key in a header**,
      whichever the tracker documents), the secret you added. Read the review screen: the secret must go to the
      tracker's host only.
- [ ] Tick one report operation that returns a long list. In **Choose operations**, press **Set up pagination** (or
      accept the suggestion) and enter the tracker's paging style, the list's path and 3 as the most pages.
- [ ] **Try it** with a range that spans more than 3 pages. Expect the combined list from exactly 3 pages and the note
      "Read 3 pages and stopped at the page limit; more pages exist."
- [ ] Raise the most pages to 50, try a range that fits in fewer pages, and expect no note and every record once.
- [ ] Build the report-to-Slack flow: an action step with that operation, then the step that posts the result to Slack.
      Run it. The Slack message holds records from the last page.

## 2. The same tracker with OAuth 2.0, authorization code

- [ ] In the tracker, create an OAuth app. Open the connector in Flow, set **Authentication** to **OAuth 2.0**, flow
      *authorization code*, the tracker's token and authorization URLs, scopes, and two secrets for the client ID and
      secret.
- [ ] Copy the **redirect URI to register at the provider** from the connector page into the tracker's app. Press
      **Connect**, approve, and expect to land back on the connector with **Connected as <you>**.
- [ ] Run the section 1 flow again. It works with no API token.
- [ ] Wait past the access token's lifetime (or shorten it at the provider) and run it again: it still works, with no
      new consent.
- [ ] Remove the client secret's value in Secrets & Variables: **Connect** says to add a value and does not open the
      provider.

## 3. The same tracker, client credentials (if the tracker offers it)

- [ ] Set the flow to *client credentials* with the client ID and secret items. Press **Test**: expect success and an
      expiry time. There is no Connect button.
- [ ] Run the flow.

## 4. LinkedIn, authorization code with refresh

- [ ] Create a LinkedIn app with the products you need; note its client ID and secret. Add the redirect URI the connector
      page shows to the app's authorized redirect URLs, exactly as shown.
- [ ] Add a connector for `https://api.linkedin.com` with OAuth 2.0, authorization code, token URL
      `https://www.linkedin.com/oauth/v2/accessToken`, authorization URL `https://www.linkedin.com/oauth/v2/authorization`
      and the scopes of the products you enabled. Press **Connect** and approve.
- [ ] Call one read operation (for example your profile) from a step. Expect your data.
- [ ] If the app is granted refresh tokens, confirm that after the access token expires a call still works and the
      connector still shows **Connected**. If it is not, confirm the connector shows **The connection expired** and
      Connect asks you to sign in again.

## 5. The token must not leak

- [ ] For every run above, open the run page, each step's output, the step's error text and the request logs
      (`log/production.log` or your log tool). Search for the access token, the refresh token, the client secret and the
      API token. None may appear, in whole or in part.
- [ ] Check the raw `Link` header and `Authorization` header are not in the step output either.

## 6. A 401 on a read gets one retry

- [ ] With a connected authorization-code connector, revoke the access token at the provider (most providers have a
      "revoke" or "disconnect app" action; revoking only the access token is enough where it is separate).
- [ ] Run a read operation. Expect it to succeed after Flow gets a fresh token, and the provider's log to show exactly one
      rejected request followed by one accepted request.
- [ ] Revoke the refresh token too, and run it again. Expect the step to fail with a clear message and the connector to
      show **Needs reconnecting** or **Not connected**; reconnecting fixes it.
- [ ] Run a write operation after revoking the access token. Expect it to fail and **not** be sent twice (check the
      provider's log).

## 7. Record a contract fixture

- [ ] For the API you chose, save one answer per page of a paginated call under `test/fixtures/files/rest/<api>/`
      (`page-1.json`, `page-2.json`, ...), taken with the tracker's own tools or `curl` and **checked for secrets and
      personal data**: remove tokens, emails, names and ids you would not publish, and keep the structure, the cursor or
      page fields and the `Link` header values (as `headers.json`, with no credentials).
- [ ] Add the path to the pull request description. A contract test that replays these pages through `Rest::Pagination`
      keeps our parsing honest against the provider's real shape.

## Out of scope

- **Instagram.** Meta's long-lived token exchange (a token swapped for a longer-lived one) is not part of this
  delivery; do not test it.
- APIs that read through `POST` (search endpoints) cannot paginate or retry a 401 yet.
