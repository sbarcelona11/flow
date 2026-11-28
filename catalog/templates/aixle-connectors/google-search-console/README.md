# Google Search Console

> **Not verified against the live service.** This package was written from the provider's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Read Google Search Console data from a workflow: the properties you can see, search performance (clicks, impressions, CTR, position by query, page, country, device or date) and submitted sitemaps. Read-only access (`webmasters.readonly`).

## Connectors

- **Google Search Console**: `https://www.googleapis.com/webmasters/v3`

Each connector signs in with OAuth 2.0 (authorization code). The package carries no credential: after installing,
open the connector and press **Connect**.

## Operations

Effects: `read` changes nothing; `write` changes data or, for a read made with POST, is treated as one; `send` reaches people and needs an approval step before it in a workflow.

| Operation | Call | Effect | Paging | Block |
|---|---|---|---|---|
| `list_sites` | `GET /sites` | read | none | `aixle-connectors/search-console-list-sites@1` |
| `query_search_analytics` | `POST /sites/{site_url}/searchAnalytics/query` | write | none | `aixle-connectors/search-console-query-search-analytics@1` |
| `list_sitemaps` | `GET /sites/{site_url}/sitemaps` | read | none | `aixle-connectors/search-console-list-sitemaps@1` |

## Known limits

- `query_search_analytics` is a POST call, so Flow treats it as a write: no automatic paging and no retry after an expired token. Ask for up to 25,000 rows with `rowLimit`, and page by hand with `startRow`.
- A write step is not re-sent if Flow cannot tell whether it ran (it ends as outcome unknown); run it again by hand.
- Search Console data starts about two days back; `dataState: all` includes fresher data that can still change.
