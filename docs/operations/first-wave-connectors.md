# First-wave connector packages

Seven ready-made REST connector packages for the services the pilots use: Google Analytics 4, Google Search Console,
Google Drive and Docs, HubSpot CRM, LinkedIn, Slack and Gemini images. Each is a declarative `api` package (connectors, operations and
one block per operation). Six sign in with OAuth 2.0; `google-gemini-image` signs in with an API key.

**Status: not verified against the live services.** They were written from each provider's public documentation and
pass every check the catalog sync and the templates repository's CI apply, but nobody has called the real APIs with
them. Each package's README.md says so and its SETUP.md ends with a "To verify" list. Run those, with the manual
checklist in [rest-connector-acceptance.md](./rest-connector-acceptance.md), before calling a package verified.

## Where they live

`catalog/templates/aixle-connectors/<slug>/`, laid out as the templates repository is (`templates/<namespace>/<slug>/`
with `template.yaml`, `README.md`, `SETUP.md` and `modules/block/*.json`), so the directory can be copied there as it
is. Nothing in Flow reads `catalog/` except the local loader below and
`test/services/templates/first_wave_connectors_test.rb`.

The namespace is `aixle-connectors`, not `aixle`: `aixle` is reserved for built-in modules, so a package in it can't
ship blocks (`Packages::SectionCheck` refuses them and `ModuleDefinition` won't store them). To publish under another
name, change `namespace` in each `template.yaml`, the `namespace` and `ref` of every block, the block files' `sha256`,
and `NAMESPACE` in `Catalog::LocalFirstWave` and the two tests.

## What each package offers

Effects: `read` changes nothing; `write` changes data, and is also what Flow calls any `POST`, even one that only reads;
`send` reaches people. Paging is Flow following the provider's cursor and returning one combined list.

| Package | Connector (host) | Operation | Call | Effect | Paging |
|---|---|---|---|---|---|
| `google-analytics-4` | Google Analytics 4 (`analyticsdata.googleapis.com/v1beta`) | `run_report` | `POST /properties/{property_id}:runReport` | write | none: `limit` up to 250,000 rows, then `offset` |
| | | `get_metadata` | `GET /properties/{property_id}/metadata` | read | none |
| | | `run_realtime_report` | `POST /properties/{property_id}:runRealtimeReport` | write | none: `limit` up to 250,000 rows |
| `google-search-console` | Google Search Console (`www.googleapis.com/webmasters/v3`) | `list_sites` | `GET /sites` | read | none |
| | | `query_search_analytics` | `POST /sites/{site_url}/searchAnalytics/query` | write | none: `rowLimit` up to 25,000, then `startRow` |
| | | `list_sitemaps` | `GET /sites/{site_url}/sitemaps` | read | none |
| `google-drive-docs` | Google Drive (`www.googleapis.com/drive/v3`) | `list_files` | `GET /files` | read | `pageToken` / `nextPageToken`, list `files`, 10 pages |
| | | `get_file` | `GET /files/{file_id}` | read | none |
| | | `create_file` | `POST /files` (metadata only) | write | none |
| | Google Docs (`docs.googleapis.com/v1`) | `create_document` | `POST /documents` | write | none |
| | | `get_document` | `GET /documents/{document_id}` | read | none |
| | | `append_to_document` | `POST /documents/{document_id}:batchUpdate` | write | none |
| `hubspot-crm` | HubSpot CRM (`api.hubapi.com`) | `list_contacts`, `list_deals`, `list_companies` | `GET /crm/v3/objects/{contacts,deals,companies}` | read | `after` / `paging.next.after`, list `results`, 10 pages |
| | | `search_contacts` | `POST /crm/v3/objects/contacts/search` | write | none: `limit` up to 200, then `after` |
| | | `create_contact` | `POST /crm/v3/objects/contacts` | write | none |
| `linkedin` | LinkedIn (`api.linkedin.com`) | `get_userinfo` | `GET /v2/userinfo` | read | none |
| | | `create_post` | `POST /rest/posts` | send | none |
| `slack` | Slack (`slack.com/api`) | `post_message` | `POST /chat.postMessage` | send | none |
| | | `list_channels` | `GET /conversations.list` | read | `cursor` / `response_metadata.next_cursor`, list `channels`, 10 pages |
| | | `list_users` | `GET /users.list` | read | same, list `members`, 10 pages |
| | | `get_channel_history` | `GET /conversations.history` | read | same, list `messages`, 5 pages |
| `google-gemini-image` | Gemini (`generativelanguage.googleapis.com`) | `generate_image` | `POST /v1beta/models/{model}:generateContent` | write | none; the answer's base64 image is kept as the step's file `image.png` (4 cents per call for `gemini-2.5-flash-image` only, another model may cost more and the budget cap then undercounts it; 10 calls per minute) |

Each operation has a block `aixle-connectors/<service>-<operation>@1` with the same effect, the operation's arguments
as its settings and one output (`aixle/record@1`, or `list<aixle/record@1>` for a paged list). `linkedin-create-post`
has no output: LinkedIn answers with an empty body. `gemini-generate-image` outputs `image: aixle/file@1`, saved as `image.png`.

Sign-in, per package: Google (`oauth2.googleapis.com` token, `accounts.google.com` consent, `access_type=offline` and
`prompt=consent` so Google returns a refresh token, read-only scopes except Drive's `drive.file` and Docs' `documents`);
HubSpot (`api.hubapi.com/oauth/v1/token`, `app.hubspot.com`); LinkedIn (`www.linkedin.com/oauth/v2`, with the
connector headers `LinkedIn-Version: 202610` and `X-Restli-Protocol-Version: 2.0.0`); Slack (`slack.com`,
comma-separated scopes, a bot token). Gemini has no OAuth: an AI Studio API key (`GEMINI_API_KEY`) is sent in the
`x-goog-api-key` header, so its connector needs no **Connect** step. For client work use a key from a billing-enabled
Google Cloud project: on the free tier Google may use prompts and images to improve its products (the install page shows
this under **Settings**). Its block `aixle-connectors/gemini-generate-image@1` has no input ports: the model id and the
prompt are typed in its settings. For the OAuth packages the client ID and secret are Config Items named in `requires.secrets`
(`GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET`, `HUBSPOT_…`, `LINKEDIN_…`, `SLACK_…`); the packages hold no value.

## A read made with POST is a write

The engine treats every `POST` as at least a write (the effect floor in `Packages::ConnectorRules`), so the GA4 reports,
the Search Console query and the HubSpot search are declared `write`. In a workflow that means:

- **No approval step is needed.** Only `send` and `irreversible` actions must come right after an approval step that
  stops the run when nobody approves (`Actions::Governance`). `write` steps run like reads in that respect.
- **No paging.** Flow follows pages only for `read` operations. Each of these operations says in its description how
  many rows one call returns and which argument (`offset`, `startRow`, `after`) asks for the next ones; add a step per page.
- **No retry after a 401.** A read answered with 401 gets one fresh token and one more try; a write is never re-sent.
  Flow refreshes a token that has reached its expiry before it calls, so this only matters when the provider rejects a
  token early (revoked, or a clock difference): the step fails and the next run gets a fresh token.
- **Not re-sent when the outcome is unknown.** If Flow can't tell whether a write step's call went out (a worker
  restart mid-call), the step fails as "may already have run" instead of calling again. Run it again by hand.
- **No "Try it".** Trying an operation from the connector page works for `GET` reads only.

`create_post` (LinkedIn) and `post_message` (Slack) are `send`, as Flow's own Slack and LinkedIn example packages are:
they reach people at once, so a workflow must put an approval step right before them.

## Load them into a local catalog

```bash
docker compose exec -T web bin/rails catalog:load_first_wave
```

`Catalog::LocalFirstWave` gives the real `Templates::CatalogSync` a local tree in place of the GitHub repository: the
seven packages, the pilot templates under `catalog/templates/aixle-pilots/` (today the **Monthly report**; see its README.md
and SETUP.md), a `namespaces.yaml` entry for `aixle-connectors` (Aixle connectors, owner `AixleHQ`) and one for `aixle-pilots`
(Aixle pilots, same owner; local catalog only, not for the repository), and every package
and publisher the catalog already lists, rebuilt from their mirrored rows so the sync doesn't withdraw them. Every
package goes through the sync's validation; one that fails is skipped and the task exits non-zero. It prints each
package's catalog page, `http://localhost:4000/templates/aixle-connectors/<slug>`; they also show on **Templates**.

- Development and test only: it refuses to run in production.
- Loading the same files again changes nothing. A changed package must have a higher `version`, as in the repository.
- The next hourly sync from the real repository replaces the local commit and withdraws the seven again (they are not
  in the repository yet). Run the task again to bring them back.

## Install and connect

Installing needs the `workflow_action_steps` flag on the company.

1. **Templates** → the package → **Install**, into a project. The page lists the hosts, which secret goes to which host
   and each operation's effect. Type the client ID and secret (for Gemini, the API key), or pick existing Config Items. The three Google packages
   use the same two items: on the second install, pick the existing ones.
2. **Install for review** leaves the connector, operations and blocks switched off and waiting until someone approves
   the install's checklist; **Install and enable** approves them as you.
3. Under **Connectors → REST APIs**, open the connector, copy the redirect URI it shows
   (`https://<your Flow address>/oauth/callback`, the same for every connector) into the OAuth app at the provider, and
   press **Connect** (not for Gemini, which uses its API key). Drive and Docs are two connectors: connect both. Until then the connector is **not connected**,
   a workflow that uses it publishes with a warning, and its actions fail with "connect this service".

Each SETUP.md says how to create the OAuth app or client at the provider and which scopes to add.

## Live verification still pending (P16a)

Nothing below has been run against a real account; each row stays **pending** until the person who owns the account runs the
package's SETUP.md "To verify" list and the matching sections of [rest-connector-acceptance.md](./rest-connector-acceptance.md).
Record each outcome in the package README ("verified on <date>" for what was observed; the rest stays listed). A package bug
found live is fixed as a new package version, never by editing a published one. The templates that use a pending package say so.

| Package | Needed | Used by | Known risk |
|---|---|---|---|
| google-analytics-4 | Google Cloud project, OAuth client, GA4 property | Monthly report | consent screen for an External app |
| google-search-console | same project, a verified site | Monthly report | none known |
| google-drive-docs | same project | Monthly report | `drive.readonly` is restricted (Google verification for External apps) |
| slack | Slack app in a sandbox workspace | Monthly report (post), reviewer notices | none known |
| google-gemini-image | billing-enabled Gemini key | Social Content Pipeline (not built) | endpoint may have moved (`/v1beta/interactions` suspected); default model shuts down 2027-03-15 |
| linkedin | LinkedIn app with "Share on LinkedIn" | Social Content Pipeline (not built) | product access can take days |
| hubspot-crm | HubSpot developer test account | Use Case Pipeline (not built) | none known |
| platform Slack chat integration | same sandbox workspace and a linked account | approval review notice | to verify: a DM to a user id; check whether `conversations.open` / `im:write` is needed first |

## Known limits

- **Slack answers errors with HTTP 200** (`ok: false`, for example `not_in_channel`), and so do a few other calls.
  Flow treats a 200 as success, so the step ends as done: check `ok` in the output in the next step.
- **LinkedIn retires API versions** about a year after release. `LinkedIn-Version` is fixed at `202610`; publish a new
  package version with a newer value before it is retired (LinkedIn answers 426 then).
- **No file content.** Drive upload and download use other addresses; `create_file` makes metadata-only files.
- **Slack public channels only** (no `groups:*` scopes).
- **Gemini images: the endpoint and the answer shape are not confirmed.** The package calls `generateContent` and its
  fixtures use an assumed answer shape; Google's current image docs describe `/v1beta/interactions` instead. One live call
  with a real key settles it (a 404, or a 400 about an unknown field, means the package needs a new version). The default
  model `gemini-2.5-flash-image` is deprecated and shuts down on 2027-03-15: review the package version and the model id
  before then. The 4 cent estimate holds only for that model. Image calls that wait for a free rate-limit slot can end
  "outcome unknown" if Google is slow (see "Image files from REST responses (P14a)" in
  [architecture/workflows.md](../architecture/workflows.md)).
- **Posting as a LinkedIn company page** (Community Management API) is not included. Instagram is out of scope.

## Verify a package

For each package, with a test account at the provider:

1. Load it locally, install it into a staging project and connect it.
2. Work through its SETUP.md "To verify" list. The main open questions:
   - GA4: the `:runReport` paths, and that Google returns a refresh token with the PKCE verifier and client secret in
     the body.
   - Search Console: `www.googleapis.com/webmasters/v3` against `searchconsole.googleapis.com`, and an escaped site URL
     in the path.
   - Drive and Docs: whether `drive.readonly` (a restricted scope that needs Google's verification for external apps)
     is wanted, or `drive.file` alone.
   - HubSpot: `/oauth/v1/token` against the newer `/oauth/v3/token`, whether the `oauth` scope is still needed, PKCE,
     refresh after the 30-minute token.
   - LinkedIn: that `202610` is an active version, PKCE on the authorization request, 60-day tokens without refresh.
   - Slack: the bot token at the top of the `oauth.v2.access` answer, PKCE, comma scopes.
   - Gemini images: the `generateContent` endpoint against `/v1beta/interactions`, the answer's `inlineData` shape, the refusal
     values, the aspect ratios and the price of any model other than `gemini-2.5-flash-image`.
3. Run the matching sections of [rest-connector-acceptance.md](./rest-connector-acceptance.md): connect, refresh, the
   401 retry on a read, no token in outputs or logs (section 5), and a contract fixture of a paged answer (section 7).
4. Fix what differs, and mark it verified: remove the "Not verified" notes from README.md, SETUP.md, the summary and the
   connector description, and raise `version`.

## Copy them to the templates repository

1. Copy `catalog/templates/aixle-connectors/` to `templates/aixle-connectors/` in the templates repository.
2. Add the publisher to its `namespaces.yaml` (the maintainers review that file):
   `- { name: aixle-connectors, display_name: Aixle connectors, verified: true, owners: [<maintainer logins>] }`.
3. Validate the checkout: `bin/rails templates:validate ROOT=/path/to/flow-templates`.
4. Once a version is in the repository it is fixed: any change to its bytes needs a higher `version`. Keep
   `catalog/templates/` in step with the repository, or remove it once the repository is the source.

## Changing a package

Edit the files, update the `sha256` of every changed block in `template.yaml` (`sha256sum modules/block/<file>`), raise
`version` if the package was published, and run `bin/rails test test/services/templates/first_wave_connectors_test.rb
test/services/catalog/local_first_wave_test.rb`. The first test pins each package's hosts, effects and paged
operations, so an unintended change to one of them fails it.

The packages bring no CHANGELOG entry: they reach users only when the templates repository publishes them, not with a
Flow release.
