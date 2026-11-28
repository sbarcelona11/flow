# HubSpot CRM

> **Not verified against the live service.** This package was written from the provider's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Read and write HubSpot CRM records from a workflow: list contacts, companies and deals, search contacts, and create a contact.

## Connectors

- **HubSpot CRM**: `https://api.hubapi.com`

Each connector signs in with OAuth 2.0 (authorization code). The package carries no credential: after installing,
open the connector and press **Connect**.

## Operations

Effects: `read` changes nothing; `write` changes data or, for a read made with POST, is treated as one; `send` reaches people and needs an approval step before it in a workflow.

| Operation | Call | Effect | Paging | Block |
|---|---|---|---|---|
| `list_contacts` | `GET /crm/v3/objects/contacts` | read | cursor `after`, up to 10 pages | `aixle-connectors/hubspot-list-contacts@1` |
| `list_deals` | `GET /crm/v3/objects/deals` | read | cursor `after`, up to 10 pages | `aixle-connectors/hubspot-list-deals@1` |
| `list_companies` | `GET /crm/v3/objects/companies` | read | cursor `after`, up to 10 pages | `aixle-connectors/hubspot-list-companies@1` |
| `search_contacts` | `POST /crm/v3/objects/contacts/search` | write | none | `aixle-connectors/hubspot-search-contacts@1` |
| `create_contact` | `POST /crm/v3/objects/contacts` | write | none | `aixle-connectors/hubspot-create-contact@1` |

## Known limits

- `search_contacts` is a POST call, so Flow treats it as a write: no automatic paging and no retry after an expired token. Ask for up to 200 contacts with `limit` and page by hand with `after`.
- A write step is not re-sent if Flow cannot tell whether it ran (it ends as outcome unknown); check HubSpot before running it again.
- List operations read at most 10 pages of at most 100 records.
