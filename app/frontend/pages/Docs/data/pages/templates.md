# Templates

Ready-made setups you can install instead of building from scratch: a single
agent, skill or connector, a board layout, a workflow, or a whole project with
its board, agents and workflows. Every template is reviewed by the Flow maintainers before
it appears in the catalog.

## Browsing

Open **Templates** in the sidebar, or go to `/templates` on your installation.
The catalog is readable without signing in, so you can share a link to a
template with someone who has no account yet.

Every template belongs to a **publisher** (its namespace), shown on the card —
with a check mark for publishers the Flow maintainers have verified. Filter the
catalog by publisher to see one vendor's templates. Two publishers can each
have a template with the same name; a template's full name is
`publisher/template`, as in `aixle/code-reviewer-agent`.

Each template page shows what it creates, what it needs from you, and what it
does **not** bring along: cards, comments, runs, secret values, integrations and
repositories never travel in a template.

## Installing

Press **Install** on the template page (you are asked to sign in first if you
are not), or, for a workflow template, press **From a template** on a project's
workflow list and choose one. Then:

- **Where it goes.** A whole-project template always installs as a new project
  that you own. Any other kind — an agent, a skill, a connector, a board, a
  workflow — can go into a project you already have, or into a new one.
- **Settings.** A template can ask for a few values, such as a branch name or a
  language. Secrets it needs can be pasted here or added later.
- **What happens.** A table lists every resource and whether it is created, an
  existing one is used, or it conflicts. A conflict means the project already
  has something with the same name but different content: choose **Install as
  copy** (it gets a `(2)` or `_2` suffix) or **Use existing**. A secret or
  variable the project already has under the same name is never used unless you
  choose **Use existing**.
- **MCP servers.** For each server the template adds, the page shows the address
  it calls or the command it launches, and which Config Item goes there.
  **Install for review** leaves the servers (and a package's connectors and
  blocks) switched off until a project writer approves them from the checklist;
  **Install and enable** approves them now, as you, for exactly what is shown.

### Packages with REST connectors and blocks

A package can bring REST connectors and blocks (behind the `workflow_action_steps`
company flag), and other packages it depends on. Before you install, the page shows:

- **Every host** the package calls, and which secret goes to which host ("API_TOKEN
  → api.example.com"). Bind each secret yourself: type a value or pick one of the
  project's secrets. A secret that already exists under the same name is never used
  unless you pick it.
- **What each operation can do**: read, write, send or irreversible.
- **The blocks and types** it adds, the packages it needs (installed first, or reused
  when the project already has that exact version), and who published it: **Your
  company**, a **verified publisher**, or **community** (reviewed by the maintainers,
  not verified).
- **Where results come from and what a call costs.** For an operation that waits for the
  provider (an image or a video render), the page adds "Fetches results from *host*, without
  signing in": the result file is fetched from that host with no secret. An operation priced per
  unit shows its price, for example "$0.10 per duration_seconds (estimated before it is sent)".
  See "Slow operations, rate limits and file links" in [Workflows](/docs/workflows).

Connectors, operations and blocks stay disabled until a project writer approves them:
**Install and enable** does it now, as you; **Install for review** leaves them on the
install's checklist, where one click approves the whole install. A workflow the package
brings can be saved before that, but a run is refused until everything it uses is
approved. The MCP `install_template` tool never approves anything.

### Updates

An installed package shows **Update available** when its publisher releases a newer
version. The update page lists every connector, operation, secret and block that
changes, and calls out a new host, a changed sign-in, a raised effect, a secret that
would go to a new host (only sent there if you tick it) and a change that breaks a
block's inputs or outputs. New block versions are added next to the old ones; your steps
stay on the old version until you move them, which today is done through the API, not
yet from the builder. An install whose package was revoked can't be updated: uninstall
it and install a good version.

### Withdrawn, revoked and uninstalled packages

A publisher can **withdraw** a version (nobody can install or update to it; what is
installed keeps working, with a notice on the install) or **revoke** it. A revoked
version's connectors, operations and blocks are switched off, a run that uses them is
refused with the publisher's reason before anything is sent, and an action that was
still waiting fails without sending. You can't approve or re-enable them. To remove a
package, press **Uninstall** on its checklist page: its connectors and blocks are
archived and switched off, and the page lists the workflow steps that still use them
if there are any. Secrets, agents and workflows it created stay in the project.

Installing the same template twice with nothing changed reuses what is already
there instead of duplicating it. A board template adds its missing columns to
the project's existing board.

## After installing: the setup checklist

The install ends on a checklist of what is left before the template runs on its
own:

- **Secrets** — paste the value; it is attached to every step that needs it.
- **Integrations** — connect GitHub, Slack or another provider; the item
  resolves by itself once it is connected.
- **Repositories** — pick one of the project's repositories to attach.
- **Sign-ins** — MCP servers that use OAuth need one sign-in from the project's
  MCP servers page.
- **Approvals** — the connectors, operations and blocks of a package installed for
  review are approved here, in one click; an MCP server is approved on the MCP
  servers page.
- **Reviewers** — a template whose approval names a reviewer role (for example
  "Account manager") installs it with nobody chosen. **Choose reviewers for ...**
  lets you pick people or teams of the project; until you do, the person who started
  the run or a company admin decides. It is done when the step has a reviewer.
- **Connect an app** — **Connect ...** appears for each app that signs in with OAuth
  (Google, Slack and the like), is not connected yet and is called by a step of the
  installed workflow. An app the package brings but no step calls has no item; one a
  step calls only optionally (the Monthly report's Slack note) still has one, so
  connect it or archive that connector. Connect it from the connector's page; the
  item resolves by itself.
- **Triggers** — every trigger is installed **inactive**, so nothing fires
  before the setup is done. Press **Activate** when you are ready. A trigger that
  runs unattended (schedule, Slack, webhook, email) still needs auto-run enabled on
  every step, and the checklist tells you which steps are missing it. A trigger
  can't be turned on, from the checklist, the workflow page, the API or a board
  column, while a **Connect** item or a required **Choose reviewers** item is open,
  and those two can't be dismissed. This covers the triggers the template installed;
  a trigger you add later to the workflow is not held back. An email trigger gets a
  new address of its own. Its sender list is not copied: a trigger that only listed
  senders comes in as **Project members**.

You can come back to the checklist at any time; items completed elsewhere are
ticked off the next time you open it.

## Workflow templates keep their canvas

A workflow template carries the workflow as drawn: its blocks and how they are
wired, its run inputs, its Transform data and Read a URL steps, and the role of
whoever reviews each approval (never the people). A package with such a workflow
uses template format 2; every other package stays on format 1, and both install.
A package that names reviewers is refused in either format.

A workflow with a **Condition** (and the then or else branch each step runs on) travels in
the package too, in format 2. So does a workflow with a **Run a workflow** step: the
workflow it runs, its **body**, is added to the package automatically, with a note
("<body> was added because <parent> runs it."), up to two levels deep, and the step's
inputs and chosen outputs are kept. Installing creates the bodies first and connects the
step to the copy it made in your project. A workflow that runs one that is missing,
archived or in another project can't be exported. A package with a Condition, or a Run
a workflow step, can't be installed in a company that does not have the logic nodes
turned on, and one with a Run a workflow step also needs action steps; the install says
which. A **For each item** step travels the same way, with the workflow it repeats
as its body and the list it reads kept as a link to the step that produces it; it needs
the same turned-on features as a Run a workflow step. Saved blocks do not carry any of these.

When you publish, the dialog asks for each approval's reviewer role. The export
stops, naming the field, if a secret value of the project appears anywhere in the
package: a step, an argument, a default, an agent's text, a skill or a block's definition. A secret kept in a header with a custom name or in a URL's
query can't be found by the check, so keep secrets in Config Items.

The **Monthly report** template (one client per run: Google Analytics 4, Search
Console, a review by your account manager, a Google Doc and a Slack note) is in the
local catalog only, and has not been checked against the live services yet. It runs
on the 3rd of each month, when GA4 and Search Console have the last days of the month.

## Publishing your own

Templates are published as pull requests to the public
[AixleHQ/flow-templates](https://github.com/AixleHQ/flow-templates) repository,
under a namespace you own. A new namespace is registered in the same pull
request, in the repository's `namespaces.yaml`; the maintainers approve it, and
from then on only its owners can change its templates.
The easiest way is to let your own agent do it: connect it to Flow's
[personal MCP server](/docs/mcp) and ask it to publish a project that works:
it follows the server's `publish-template` guide (`/flow:publish-template` in
Claude Code). It exports the project, helps you turn project-specific
values into install settings, and opens the pull request. Flow never stores
your template or holds access to the repository.

A format 2 package can't be published to the public repository yet: its checks know
only format 1. Until they learn format 2, such packages live in local and company
catalogs.

Anything that cannot be carried safely stops the export with a reason — for
example a literal value in an MCP header, which has to become a
[secret](/docs/secrets) first.

An approval step in a workflow's `template.yaml` can set `allow_edit: true` under
its `kind_config` to let the reviewer edit the step's `.md` and `.txt` output
files (up to 200 KB each) before approving. It must be `true` or `false`, and
defaults to `false`.

It can also set `max_revisions` (a whole number from 0 to 5, default 0) to let the
reviewer send the work back for another version. The approval must wait on exactly
one agent step, no other step may wait on that agent step, and that agent step's
`skip_policy` must not be `if_outputs_exist`; otherwise the package is refused.

## Publishing to your company

To share connectors, blocks and workflows with your own company only, open a
project's **Blocks** or **REST APIs** tab and press **Publish to company
catalog**. Pick what to include, name the package and give it a version. Only
reviewed, enabled connectors and blocks can be published, and the export
stops with a reason when something cannot travel. The package is a snapshot:
it names the secrets it needs and never carries their values, and a published
version never changes. To change it, publish a higher version.

Your company's packages are listed under **Your company** on the Templates
page, with the member who published each one. Only members of your company can
see or install them, and installing one shows what it calls and asks for approval
first, as for any package. A company admin, or the member who published a version, can
**withdraw** it (nobody can install it any more; what is installed keeps working) or
**revoke** it: every connector, operation and block installed from a revoked version is
switched off, and runs and pending actions that use them stop at once. Publishing,
withdrawing and revoking need your own signed-in session, so a personal token or an
operator acting as you cannot do them. A company package can't bring an MCP server of
its own; publish the workflows that need one from the public catalog instead, or add the
server in each project.

## For operators

- Every installation mirrors the same public repository and shows only what it
  has mirrored; installs never fetch anything live.
- The mirror syncs every hour. **Admin → Catalog syncs → Sync template catalog**
  runs it immediately.
- A template the maintainers withdraw disappears from the catalog and can no
  longer be installed. Projects that already installed it are not changed.
