# Google Analytics 4

> **Not verified against the live service.** This package was written from the provider's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Read Google Analytics 4 data from a workflow: run a report over a date range, run a realtime report, or list the dimensions and metrics a property offers. Read-only access (`analytics.readonly`).

## Connectors

- **Google Analytics 4**: `https://analyticsdata.googleapis.com/v1beta`

Each connector signs in with OAuth 2.0 (authorization code). The package carries no credential: after installing,
open the connector and press **Connect**.

## Operations

Effects: `read` changes nothing; `write` changes data or, for a read made with POST, is treated as one; `send` reaches people and needs an approval step before it in a workflow.

| Operation | Call | Effect | Paging | Block |
|---|---|---|---|---|
| `run_report` | `POST /properties/{property_id}:runReport` | write | none | `aixle-connectors/ga4-run-report@1` |
| `get_metadata` | `GET /properties/{property_id}/metadata` | read | none | `aixle-connectors/ga4-get-metadata@1` |
| `run_realtime_report` | `POST /properties/{property_id}:runRealtimeReport` | write | none | `aixle-connectors/ga4-run-realtime-report@1` |

## Known limits

- `run_report` and `run_realtime_report` are POST calls, so Flow treats them as writes: no automatic paging and no retry after an expired token. Ask for up to 250,000 rows with `limit`, and page by hand with `offset`.
- A write step is not re-sent if Flow cannot tell whether it ran (it ends as outcome unknown); run it again by hand.
- GA4 quotas are counted in tokens per property per hour and per day; a large report spends more of them.
