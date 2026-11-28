# Slack

> **Not verified against the live service.** This package was written from the provider's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Post to Slack and read from it in a workflow, with your own Slack app's bot: post a message, list channels and members, and read a public channel's messages. This is a REST connector you install per project; it is separate from Flow's built-in Slack integration.

## Connectors

- **Slack**: `https://slack.com/api`

Each connector signs in with OAuth 2.0 (authorization code). The package carries no credential: after installing,
open the connector and press **Connect**.

## Operations

Effects: `read` changes nothing; `write` changes data or, for a read made with POST, is treated as one; `send` reaches people and needs an approval step before it in a workflow.

| Operation | Call | Effect | Paging | Block |
|---|---|---|---|---|
| `post_message` | `POST /chat.postMessage` | send | none | `aixle-connectors/slack-post-message@1` |
| `list_channels` | `GET /conversations.list` | read | cursor `cursor`, up to 10 pages | `aixle-connectors/slack-list-channels@1` |
| `list_users` | `GET /users.list` | read | cursor `cursor`, up to 10 pages | `aixle-connectors/slack-list-users@1` |
| `get_channel_history` | `GET /conversations.history` | read | cursor `cursor`, up to 5 pages | `aixle-connectors/slack-get-channel-history@1` |

## Known limits

- Slack answers most errors with HTTP 200 and `ok: false` (for example `not_in_channel`, `channel_not_found`, `ratelimited` is a 429). Flow treats an HTTP 200 as success, so a refused call still ends the step as done; check `ok` in the output in the next step.
- `post_message` is a **send**: a workflow step that uses it must come after an approval step that stops the run when nobody approves.
- Only public channels with these scopes. Private channels need `groups:read` and `groups:history` (a new package version, and connecting again).
- Slack rate limits are per method (about 1 message per second per channel for `chat.postMessage`).
