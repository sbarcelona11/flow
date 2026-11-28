# Google Drive and Docs

> **Not verified against the live service.** This package was written from the provider's public documentation and checked by Flow's
> package validator, but nobody has called the real API with it yet. See SETUP.md, "To verify", before relying on it.

Work with Google Drive and Google Docs from a workflow: search and list files, read a file's metadata, create a folder or an empty file, and create, read and append to Google Docs. The package has two connectors, **Google Drive** (`www.googleapis.com/drive/v3`) and **Google Docs** (`docs.googleapis.com/v1`), because Flow sends a connector's token only to its own host. Each is connected on its own, with the same OAuth client.

## Connectors

- **Google Drive**: `https://www.googleapis.com/drive/v3`
- **Google Docs**: `https://docs.googleapis.com/v1`

Each connector signs in with OAuth 2.0 (authorization code). The package carries no credential: after installing,
open the connector and press **Connect**.

## Operations

Effects: `read` changes nothing; `write` changes data or, for a read made with POST, is treated as one; `send` reaches people and needs an approval step before it in a workflow.

| Operation | Call | Effect | Paging | Block |
|---|---|---|---|---|
| `list_files` | `GET /files` | read | cursor `pageToken`, up to 10 pages | `aixle-connectors/drive-list-files@1` |
| `get_file` | `GET /files/{file_id}` | read | none | `aixle-connectors/drive-get-file@1` |
| `create_file` | `POST /files` | write | none | `aixle-connectors/drive-create-file@1` |
| `create_document` | `POST /documents` | write | none | `aixle-connectors/docs-create-document@1` |
| `get_document` | `GET /documents/{document_id}` | read | none | `aixle-connectors/docs-get-document@1` |
| `append_to_document` | `POST /documents/{document_id}:batchUpdate` | write | none | `aixle-connectors/docs-append-to-document@1` |

## Known limits

- `create_file`, `create_document` and `append_to_document` are writes: never paginated, never re-sent after an expired token, and not re-sent if Flow cannot tell whether they ran (outcome unknown).
- Uploading or downloading file content is not offered (Drive uses separate upload and export addresses).
- `list_files` reads at most 10 pages; with `fields`, keep `nextPageToken` and `files(...)` in it.
