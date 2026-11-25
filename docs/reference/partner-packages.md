# Publishing packages from your own repository (partners)

This guide is for a partner company whose packages Aixle Flow lists in its public
template catalog from the partner's own GitHub repository. Flow's maintainers register
your repository; after that, a package you push is picked up by the hourly catalog sync,
held for review, and listed once an administrator approves it.

## What Flow gives you and what it keeps

- **Your namespace.** An administrator assigns you one namespace (for example `acme`).
  Your repository may publish only that namespace. Display name, URL, owners and the
  `verified` mark are set by Flow's administrators; nothing in your repository can set them.
- **A review before listing.** While review is required on your source (the default), a new version is held until an administrator approves it.
- **Suspension.** An administrator can suspend your source at any time.

## Repository layout

```
revoked.yaml                       optional
templates/
  acme/                            your namespace, the only directory allowed here
    acme-api/
      template.yaml                required
      README.md                    required by templates:validate, recommended for users
      SETUP.md                     required by templates:validate when the package needs secrets, integrations or repositories
      modules/block/list-clients@1.json
```

- Packages sit at `templates/<namespace>/<slug>/`. A package under another namespace is
  skipped (not mirrored).
- There is no `namespaces.yaml`. If you have one it is ignored by Flow.
- The repository is read from the branch the administrator registered (default `main`).
  Only `api.github.com` and `codeload.github.com` are contacted; your repository cannot
  point Flow anywhere else.
- Limits: at most 200 packages per repository (a larger one is refused whole), and at most
  5 MB of files per package, not counting `template.yaml`.

## `template.yaml`

The format is the one every package uses (`format_version: 1`, schema in
`config/templates/template.v1.json` of the Flow repository). The points that decide
whether a package is accepted:

- `namespace` and `slug` must equal the directory path (`templates/acme/acme-api` means
  `namespace: acme`, `slug: acme-api`).
- `version` is an integer you raise with each change.
- A package carries secret **names** only, declared under `requires.secrets`, never a value.
  Any string that looks like a credential is refused.
- Connector base URLs must be `https`, with a public host name (no IP address, no user info).
  Each operation declares its `effect` (`read`, `write`, `send`, `irreversible`), and the
  effect cannot be lower than the HTTP method allows.
- `requires.packages` pins dependencies by `ref: namespace/slug@version` and `digest`
  (no ranges). The digest is the package's digest as Flow computes it; `rake templates:validate`
  reports a mismatch with the digest it expects.
- Files listed under `modules` carry a `sha256` that must match the file's bytes.

## Versions never change

A version number, once seen by Flow, is fixed. If a package's bytes change, its `version`
must go up. The same version with different bytes is refused whole (skipped, not mirrored), and the version already listed stays as it was.
Removing a package from the repository withdraws its versions: no new installs, installed
copies keep working.

## Asynchronous operations, connectors and hosts

An operation that returns a handle and finishes later declares an `async` section:

```yaml
async:
  handle: { body_path: "id" }
  status:
    path: "/jobs/{handle}"
    state_path: "status"
    done_values: ["succeeded"]
    failed_values: ["failed"]
  result:
    result_url_path: "output.url"
    content_types: ["video/mp4"]
    max_bytes: 209715200
  result_hosts: ["files.example.com"]
  idempotency_header: "Idempotency-Key"
  deadline_seconds: 3600
```

- `result_hosts` lists every host the result file is downloaded from (at most 10). Flow shows
  these hosts to the person installing and to the administrator reviewing your version; a
  result URL on another host is not fetched.
- `deadline_seconds` is between 60 and 86400. `result.max_bytes` is capped at 500 MB.
- A connector may declare `rate_limit` and an operation `cost_cents` or `unit_cost_cents` and
  `quantity_path`; Flow shows these at install.

The complete working example is `test/fixtures/files/templates/video-provider/` in the Flow
repository.

## Revoking a version

`revoked.yaml` at the repository root is a list. Entries for other namespaces are ignored.

```yaml
- template: acme/acme-api
  version: 2            # omit to revoke every version
  kind: revoked         # or withdrawn
  reason: Sends invoices twice.
```

An entry with `kind: revoked` (the default) stops the version being installable and makes
Flow disable what it created in projects that installed it. `kind: withdrawn`, like removing
a package or version from the repository, only stops new installs: installed copies keep
working. A revocation is never lifted: publish a new, higher version. A
`revoked.yaml` that cannot be read stops the whole sync before anything is written.

## What Flow's review checks

When a new version appears, while review is required on your source (the default), it is stored as **held**: not listed, not installable, not offered
as an upgrade. An administrator opens the version page and sees what the install screen
shows (the hosts the package calls, which secret goes to which host, what each operation can
do, the modules and dependencies), what installing it creates, the whole `template.yaml`
(as a diff against the previous approved version) and a file-by-file diff. They approve or reject it. A rejected version stays on record so the same bytes
are not reviewed again; to change the outcome, publish a new version. The outcome of a review
is communicated to you by the Flow administrator; the product does not notify partners.

A version also has to pass the same validation the install does. A package that fails it is
skipped (not mirrored). **Declarative only:** a partner package may not ship a container tool
(a tool with a `docker_image` or `command`) or an MCP server that launches a command
(`transport: stdio`); it is skipped like any other invalid package. A later phase may allow them.
A connector (`mcp_servers[].connector`) is accepted only when its manifest target is remote; a connector
package target (npm, pypi, anything launched through `npx`/`uvx`) is refused for the same reason, as is
a connector whose manifest or target cannot be resolved.

Flow administrators see the skipped packages and each reason on the source (the last run's, up
to 50). Partners do not: run `templates:validate` locally to see the same reasons, or ask your
Flow contact.

## Dependencies

A package may depend on packages of your own namespace and on **approved public versions** of
other namespaces, pinned by version and digest. A dependency that is held, rejected, revoked
or missing skips the package until the dependency is available; the next sync tries again.
Publish a dependency before the packages that need it.

## Suspension

An administrator can suspend your source with a reason. Every version of your namespace is
revoked, installed copies are disabled, and the sync skips your repository. Reactivating the
source does not lift the revocations; publish new versions.

## Validate before you push

The check Flow's CI uses for its own repository runs in single-namespace mode on yours. It
reports the same content problems the sync would skip a package for: another namespace, a container tool or an MCP server that launches a command,
more than 200 packages, a package over 5 MB, the validator's rules, a directory that does
not match `namespace/slug`, a missing `README.md`, a missing `SETUP.md` when the package needs setup (secrets, integrations or repositories), and a dependency on a
version that is not in your repository. A dependency on another namespace is reported as a
warning: Flow checks at sync time that it is an approved public version with that digest.

```bash
bin/rails templates:validate ROOT=/path/to/your-repo NAMESPACE=acme
```

Add `BASE=/path/to/base-checkout` (your default branch checked out elsewhere) to also report
a changed package whose version was not raised. The task exits non-zero on any error.

### Without a Flow checkout

Flow publishes its web image to `ghcr.io/aixlehq/flow-web` (tags `X.Y.Z`, `X.Y`, `X`; `latest` only moves on stable releases).
No dedicated validator image exists. The command below is a template, not a tested
recipe: it runs the rake task inside the web image with your repository mounted read-only.
It needs Docker, a pull of the image, and a Flow version at least as new as the one you
publish to. Replace `X.Y.Z` with that version.

```bash
docker run --rm \
  --entrypoint bin/rails \
  -e RAILS_ENV=production -e SECRET_KEY_BASE=unused-for-validation \
  -v "$PWD":/partner:ro \
  ghcr.io/aixlehq/flow-web:X.Y.Z \
  templates:validate ROOT=/partner NAMESPACE=acme
```

The task loads the Rails environment, so the image may also ask for the settings a
production boot requires (a database URL, for example). If it does, use a Flow checkout
and the command above instead, or ask your Flow contact for the current recommended
invocation.

The image runs as root with `--entrypoint`. The command has not been run end to end; Flow
should run it once before this guide goes to a partner.
