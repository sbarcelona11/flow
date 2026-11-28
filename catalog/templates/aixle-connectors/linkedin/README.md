# LinkedIn

> **Not verified against the live service.** This package was written from the provider's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Read the connected LinkedIn member's profile and publish a text post as that member. Posting as a company page (Community Management API, `w_organization_social`) is not included.

## Connectors

- **LinkedIn**: `https://api.linkedin.com`

Each connector signs in with OAuth 2.0 (authorization code). The package carries no credential: after installing,
open the connector and press **Connect**.

## Operations

Effects: `read` changes nothing; `write` changes data or, for a read made with POST, is treated as one; `send` reaches people and needs an approval step before it in a workflow.

| Operation | Call | Effect | Paging | Block |
|---|---|---|---|---|
| `get_userinfo` | `GET /v2/userinfo` | read | none | `aixle-connectors/linkedin-get-userinfo@1` |
| `create_post` | `POST /rest/posts` | send | none | `aixle-connectors/linkedin-create-post@1` |

## Known limits

- `create_post` is a **send**: a workflow step that uses it must come after an approval step that stops the run when nobody approves.
- The `LinkedIn-Version` header is fixed at 202610. LinkedIn retires each version about a year after release; publish a new package version with a newer value before then.
- `create_post` answers with an empty body (the id is in a header), so its block has no output.
- LinkedIn reads `commentary` as its "little text" format: reserved characters such as ( ) [ ] { } < > @ # * _ ~ | must be escaped with a backslash, or the post is refused or cut short.
- A send step is not re-sent if Flow cannot tell whether it ran (it ends as outcome unknown); check LinkedIn before posting again.
