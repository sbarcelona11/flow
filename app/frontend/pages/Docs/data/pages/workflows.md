# Workflows

A Workflow is a DAG of Steps that together accomplish a business
process — a code review, a feature spec, a bug triage. Each Step is one
agent session in one container.

> **info** The app names these levels differently from the API: a **Step** on
> this page is a **session** everywhere in the app (the workflow builder, runs,
> session lists, run options), and a **SubStep** is a **step**. The API, the
> MCP tools (`create_workflow_step`, `create_sub_step`) and the field names below
> keep `step` and `sub_step`.

## Anatomy of a Workflow

| Field                            | Description                                                                 |
| -------------------------------- | --------------------------------------------------------------------------- |
| `name`                           | Unique within its project.                                                   |
| `description`                    | What the workflow accomplishes.                                              |
| `config.base_tool_ids`           | Tools always available to every step in this workflow.                       |
| `config.base_skill_ids`          | Skills always injected into agent context.                                   |
| `config.base_mcp_server_ids`     | MCP servers always connected.                                                |
| `config.base_asset_ids`          | Files always pre-loaded into `/workspace/assets/`.                           |
| `config.base_integration_ids`    | Coder, Slack and Teams integrations every step may act through. Never inherited, see [Integrations of a session](#integrations-of-a-session). |
| `config.inherit_all_project_resources` | If true, the project's resources merge in additively; its repositories only when no level names one. |

A workflow has no mode of its own. Each run picks its `mode` when it starts:
**Fully automatic** (`non_interactive`), **Interactive** (`interactive`, approve
each step) or **Custom** (`mixed`, auto-run chosen per step).

## Anatomy of a Step

One Step = one agent session = one container = one major deliverable.

| Field                  | Description                                                              |
| ---------------------- | ------------------------------------------------------------------------ |
| `name`                 | Step name.                                                               |
| `position`             | Order in workflow.                                                       |
| `instructions`         | **The most important field.** Markdown instructions for the agent.       |
| `agent_id`             | Which agent persona runs this step.                                      |
| `allow_non_interactive`| Can the step run with no user in the loop.                                |
| `skip_policy`          | `never`, `if_outputs_exist`, or `manual`.                                |
| `on_failure`           | `retry`, `skip`, or `fail` (default). A step that stopped on its owner's agent quota is not retried — the same account would fail again. In a run a team handed out, a quota stop or a failed login hands the step to the team's next member whatever this says, without using a retry. |
| `max_retries`          | Times a failed step starts again when `on_failure` is `retry`: 1–10.     |
| `budget_cents`         | Spend cap for this step in a run, in cents (set as dollars in the builder). Empty means no cap. See Budget caps below. |
| `tool_ids`             | Tools available in this step (merged with workflow base). A step gets only the tools attached here or to the workflow, plus the session-lifecycle and sub-step tools. |
| `skill_ids`            | Skills injected (merged with workflow base).                             |
| `mcp_server_ids`       | MCP servers connected (merged with workflow base).                       |
| `repository_ids`       | Repos cloned under `/workspace/repo/` (merged with workflow base).       |
| `integration_ids`      | Integrations this step may act through, added to the workflow's (see [Integrations of a session](#integrations-of-a-session)). |
| `depends_on_step_ids`  | DAG dependencies — enables parallel execution.                           |
| `preferred_model`      | LLM model override for this step.                                        |
| `reasoning_effort`     | Reasoning effort the step's CLI runs at (`low`, `high`, …). Unset keeps the CLI's default. It needs an explicit `required_agent_runtime` and `preferred_model`: a level without either is refused, so clear the level with them. Only the levels that runtime takes for that model are accepted. The CLI may still lower or ignore a level the model doesn't support. |
| `input_asset_specs`    | Expected inputs. A required one is checked before the step starts; a missing one fails the step ("Required input missing"). Needed only for files picked when a run starts: an `@` reference is checked without one. |
| `output_asset_specs`   | Expected outputs. A required one is checked when the step ends; a missing one fails the step ("Output validation failed"). A name is the file's path under `/workspace/outputs/` (a `/workspace/…` prefix is dropped), or a glob such as `reports/*.md`; `dir/**` takes everything under `dir`. |

## Integrations of a session

A session gets only the integrations in its **integration set**. For a workflow
step the set is the workflow's **Integrations** list plus the step's own, the
integrations of the repositories attached to the step, and the integration the
run started from (the Slack or Teams install of the message that started it, or
the integration of the tracker that did). A set is never widened by
`inherit_all_project_resources`: an integration is access to an external account,
so each one is attached by hand.

Only Coder, Slack and Teams integrations can be attached. GitHub, GitLab,
Bitbucket and Azure DevOps are reached through repositories: a session's set holds
the connection of every repository attached to it. Trackers are reached through
the project's trackers, and AWS through roles.

A tool that acts through an integration (the `coder_*`, `chat_*` and Azure
DevOps build tools) is served when it is attached **and** its provider's
integration is in the session's set; for the Azure DevOps build tools, that means
a repository of the connection is attached. It takes an `integration_id`, which may be
left out when the set holds exactly one integration of that provider; with
several, leaving it out is an error that lists them. An id outside the set is
refused. The agent is told its integrations (id, name, provider) in its context.

An interactive session chooses its integrations in the new-session form, which
preselects the project's Coder integration and every Slack and Teams install the
project can see. Over the API,
`POST /api/v1/terminal_sessions` takes `integration_ids`; **a session created
without it has no integrations.** Restoring a suspended session copies its set.
Over MCP, `list_integrations` lists what can be attached, and the workflow and
step tools take `base_integration_ids` and `integration_ids`.

Duplicating a workflow inside its project keeps its integrations; copying it to
another project drops them, and a template carries none: attach the receiving
project's own.

## DAG and parallelism

A Step with `depends_on_step_ids: []` can start as soon as the workflow
run begins. Steps with dependencies wait until *all* listed
prerequisites complete successfully. Sibling steps that share no
dependency relationship run **in parallel**, each in its own container.

Dependencies cannot form a cycle: saving a step that would end up waiting on
itself is rejected with the cycle spelled out. If a run is left with steps that
can never start, it fails with `failure_reason: unsatisfiable_dependencies`
instead of reporting completion.

```
       ┌── Step B (lint)  ─┐
Step A ┤                   ├── Step D (merge)
       └── Step C (test)  ─┘
```

A step's starting context summarizes only the steps it depends on, directly or
through others, each from its latest completed or skipped attempt. In the diagram,
Step D gets A, B and C; Step B gets only A, never C, which runs beside it.
For spec-first workflows and the context budget, see
`docs/user-guide/token-efficient-workflows.md` in the repository.

Aixle Flow uses **Temporal** to orchestrate this — runs survive process
restarts, retries are durable, and you can attach to a long-running
workflow from a fresh page reload.

## SubSteps

SubSteps are what the builder shows as a session's steps. They are **not**
separate sessions — they're a checklist inside one container session. They
reach the agent as a numbered list under the Step's instructions, and the
agent marks each one with the `mark_sub_step` tool. Use them when you want
visible progress for a long step (e.g. "1/5: scanned codebase",
"2/5: drafted plan"…). Neither their order nor their `required` flag is
enforced at run time.

## Execution flow

```
WorkflowRun  (pending → running → completed | failed)
├── StepRun 1                      ← one container
│   ├── TerminalSession
│   ├── SubStepRun 1.1 → 1.2 → 1.3
│   └── Produces: WorkflowRunAssets
├── StepRun 2  (waits on StepRun 1 if depends_on_step_ids)
└── StepRun 3
```

A `WorkflowRun` can be triggered by:

- a column binding (auto or manual),
- the **Run workflow** button on a task,
- the workflow's "Run" button outside the board,
- a schedule, a Slack or Teams message, an email to the trigger's address, an
  inbound webhook, an event in a connected tracker, or a review or comment on a
  pull request,
- the API (`POST /company/:company_slug/projects/:project_id/workflow_runs`).

> **info** All of these flow through one event pipeline, and each off-board trigger carries a `subject_policy` deciding whether the run gets a board task. See [Triggers and Gates](/docs/triggers-and-gates) for the full model — including why a CI **gate** is not a trigger.

## Approval gates and human-in-the-loop

For a step that should pause for a human:

1. Set `allow_non_interactive: false` on the step.
2. The container starts but the agent waits for explicit approval.
3. The UI shows an **Approve / Retry / Skip** control on the step run.

The API endpoints behind those buttons:

- `POST /company/:company_slug/projects/:id/workflow_runs/:run_id/approve_step`
- `POST /company/:company_slug/projects/:id/workflow_runs/:run_id/retry_step`
- `POST /company/:company_slug/projects/:id/workflow_runs/:run_id/skip_step`

To pause for a person without starting an agent session, use an approval step
instead (see [Approval and wait steps](#approval-and-wait-steps)).

## Approval and wait steps

Besides agent steps, a workflow has two kinds of control step. Action steps, which call a tool, are covered under
[Action steps](#action-steps). Control steps start no
agent session, cost no agent time, and take their place in the DAG like any
step, including next to agent steps in a parallel batch. Add one with
**Add an approval** or **Add a wait** in the builder, or change a step's
**Step type**. A control step never stops a workflow from running fully
automatic, so a scheduled or webhook trigger still fires a workflow that has
one.

**Approval.** The run stops at this step until a person decides.

- **Expires after** is 1 to 144 hours (default 24).
- **If no one decides** is **Fail** (default) or **Skip**: when the time runs
  out the step fails, or is skipped and the run goes on.
- **Who can decide** (optional) names the people, or a team of the project, who
  decide this approval. Without it, the person who started the run or a company
  admin decides, as before. See "Naming who decides" below.
- **Allow the reviewer to edit the text** (off by default) lets the reviewer
  change the text outputs the step is holding before approving.
- **Versions the reviewer can request** (0 to 5, default 0, which turns
  it off) is how many times the reviewer can send the work back. It appears
  only when exactly one of the steps the approval waits on is an agent step (it may also wait on other kinds), that agent step has
  no other step waiting on it, and its skip rule is not "skip if outputs
  exist"; otherwise Save is refused.

On the run page the step shows an approval panel. A reviewer chooses
**Approve** or **Reject** and may add a note. Approving continues the run;
rejecting fails the step ("Rejected by NAME"). The step waits for a person
even in a non-interactive run. Once someone has decided, a second decision is
refused. Agents cannot approve it through the `approve_step_run` tool.

**Naming who decides.** In **Who can decide** (shown in the builder when the
`workflow_action_steps` flag is on) pick people and teams of the project. The rule
is fixed on the step of the run when the run creates it, and the people it names are
worked out when the approval opens (a team by the members it has at that moment). Then:

- Only a listed person or a company admin can approve, reject, request another
  version, edit the text or skip it. The person who started the run loses that
  right, unless they are listed. The first decision wins; a later one is refused.
- A listed person who no longer has access to the project is not counted. If none
  of them can still decide, only a company admin can. If every named person has left
  by the time the approval opens, nobody is emailed and it waits for an admin or the timeout.
- Editing the step while the run is under way changes nothing for that run. A company admin cannot skip a named
  approval before it has opened, because nobody has been asked yet.
- Approvals with no one named keep the old rule (the person who started the run or
  a company admin).
- Each listed person gets an email when the approval opens, with a link to the run. A person who linked their Slack
  account (see [Connecting Slack](/docs/slack)) also gets a Slack message with the same news, when your company has Slack
  connected; the email is the one that always goes, and approving is done in Aixle, not in Slack.
  A reminder goes halfway to the timeout, to those who can still decide and only
  while nobody has decided. There is no reminder when **If no one decides** is
  **Skip**. Untick **Email them when the approval opens** to send nothing. If the
  email step is retried, nobody is emailed twice.
- The run page shows **Waiting for** and the names (a person's email stands in for
  a name they have not set), to everyone who can see the run, and a person who
  cannot decide is told so.
- Only the web run page and the `skip_step_run` tool decide an approval today; Slack,
  Teams and chat have no approval path. A person who is not the run's starter can't use
  `skip_step_run` even when listed.

**Editing before approving.** When **Allow the reviewer to edit the text** is on,
the approval panel lists the output files, ending in `.md` or `.txt`, of the
steps this approval waits on, and a person who can decide the approval (see
**Who can decide**) can open one, change it and save it. Approving then
sends the edited text to the next steps; the original is kept and the edit is
noted on the step. Each file can be up to 200 KB, and the run page loads at most
20 files and 1 MB of text at a time. A file that is larger, of another kind (for
example an image), over that per-page budget or not valid UTF-8 text is not
offered for editing. An edit is refused if the
output changed since the reviewer opened it; reload and edit again.

**Request another version.** When the limit is above 0 and revisions are left,
the approval panel has a **What should change?** box (up to 2,000 characters)
and a **Request another version** button, with the number of revisions left. The
step before the approval runs again with the reviewer's feedback added to its
prompt, and it sees its own previous text and the reviewer's edits. When it
finishes, the same approval opens again, marked "Revision 1 of 2" and so on.
The run page labels the re-run as a revision, not a retry. While a new version
is pending the approval cannot be edited or decided. At the limit the box goes
away and the reviewer can only approve or reject. If the re-run writes a file
under a new name, the steps after the approval receive that file beside the
old ones; a file with the same name replaces the earlier one. Only someone who can
decide the approval can request another version.

**Wait.** The run pauses at this step, then continues by itself.

- **For** sets a duration in hours and minutes, up to 144 hours.
- **Until the time in shared context key** reads an ISO 8601 time from the
  run's shared context (for example `reminder_at`, a dotted snake_case key). A
  time already past continues at once; a missing or unreadable time, or one
  more than 6 days away, fails the step.

A wait cannot be approved. **Skip** it to stop waiting.

## Action steps

An action step calls one tool without an agent: a tool of a connected MCP server
one of your Wrappers, or an operation of a REST API connector. Its result is saved as a file for the next steps. Action
steps are behind the `workflow_action_steps` flag, so your company must have it
on. Add one with **Add an action**.

- **Tool** lists the tools of the project's MCP servers, your Wrappers and the
  operations of your REST APIs (shown as the connector, the method and the path). A tool
  whose definition changed since it was approved is disabled until the server is
  approved again.
- **Arguments** are generated from the tool's schema. Write `{{context:key}}` to
  fill a value from the run's shared context, or `{{output:<step>:<file>}}` to use a
  file an earlier step wrote (see below).
- **Effect** says what the call does outside Aixle Flow: **read**, **write**,
  **send** or **irreversible**. It starts at what the tool declares and can only be
  raised.
- **Output file** is where the result is saved (default `result.json`, up to 10 MB). An operation that returns an image
  saves an image file instead (the builder proposes `result.png`; the answer can be up to 20 MB). See "Image answers and the
  AI-generated label" below.

**REST APIs.** Under **Connectors → REST APIs**, add a connector with the API's
`https` base URL (including its base path, without credentials) and how it
authenticates: none, a bearer token, an API key in a header or in the query string,
basic authentication or OAuth 2.0 (see "Sign in to a REST API with OAuth 2.0" below). The secrets are names of your Secrets & Variables, never
pasted values. Then add operations by hand or **Import** them from an OpenAPI
document (JSON or YAML, up to 2 MB, pasted as text or fetched from an `https` URL) or
from a cURL command. Imports show a list of drafts to review before anything is
saved; credentials in a cURL command are dropped, never stored. Each operation has a
method, a path such as `/items/{id}`, the inputs it takes and an effect: **read** or
higher for `GET`, **write** or higher for the other methods. Calls go only to the
connector's host, don't follow redirects, and accept responses up to 10 MB. A
disabled or archived connector or operation makes the action fail as missing.
A workflow with REST actions exports as a template together with its connectors and operations (see [Templates](/docs/templates)).

**Why an approval comes first.** A **send** or **irreversible** action must depend
directly on an approval step that fails when it expires or is rejected. The builder
warns and offers **Add an approval before it**, and saving refuses the workflow
without one. At run time the action stops with "not approved" unless that approval
was granted in the same run.

**From a block.** A block is a ready-made, pre-configured way to call one tool, with
a name, a short description and just the settings that matter. Choose **Add from a
block** instead of **Add an action**, pick a block, and fill in its settings (they can
use `{{context:key}}` and `{{output:<step>:<file>}}`). The step is an ordinary action:
the tool is fixed by the block, and the step remembers which block it came from. A
block can raise the effect of its tool, never lower it, so the approval rules above
apply unchanged. The output file is named after the block's result port, as `<port>.json` (`<port>.png` for a block that returns an image). A block that is invalid, or needs something your project doesn't have
yet, is shown with the reason and can't be used. A block's settings are a guide, not a
hard limit: a value that comes from a reference is only checked when the step runs,
against the tool itself. Blocks are made in **Connectors → Blocks**, from a REST service or by saving steps on the canvas (see "Adding REST services and blocks").

When a block's setting expects a kind of value (a type, such as money or a list of
files) and you pass it the result of another block that produces a different kind,
the builder lists a **type mismatch** under the step, and the run doesn't start until it is fixed. If the earlier step produces a list and this one takes a single item, it
tells you that it needs a For each item step.

**Passing a previous step's output to an action.** In an argument, write
`{{output:<step>:<file>}}` (pick it with `@` in the builder) to use a file an earlier
step wrote. On its own, the whole argument becomes that file's value: a `.json` file
as the JSON it contains, any other file as text, up to 1 MB. Inside a longer text it
is pasted in as text, and the whole text can be up to 256 KB. An action can use up to
20 such references. The step must run before the action and must declare that file,
or the workflow can't be saved. If the file is missing or too large when the action
runs, the step fails with a message naming the file, before anything is called. What
the file contains is only data: it is never read as another reference or instruction.
Wrapper tools can't take outputs in their arguments; use an MCP tool or a REST
operation. Because an action is called at most once, retrying an action that already
ran still stops with the outcome unknown, whether or not the file is still there.

Two limits to know. An approval that comes before the step that writes the file
approves the action, not the content: if you want the approver to see what will be
sent, put the step that writes it before the approval. And a workflow that holds an
invalid reference can't be archived, restored or reverted until you fix it.

**Runs.** An action is called at most once. If Flow cannot tell whether a call that
changes something went through (a lost connection, a server error), the step fails
as outcome unknown instead of calling again, so check the other system before
retrying. Retrying a run that already sent something, or whose outcome is unknown,
asks you to confirm on the run page. On the run page the action card shows what was
called; **Skip action** stops waiting for it, though a call or Wrapper it already
started may still complete. An action cannot be approved or rejected.

### Transform data

A **Transform data** step shapes data without an agent: it reads named inputs, runs
one expression and saves the result as a file. It is an action step with the effect
**read**, so it never needs an approval before it. Add it from the **Data** list in
the canvas palette or from the node search (see "Adding a node"), behind the
`workflow_action_steps` flag.

- **Inputs** are names you choose, each filled with `{{output:<step>:<file>}}` or
  `{{context:key}}` (for example `{{context:input.region}}`, see "Run inputs"). A
  `.json` file arrives as the data it holds, any other file as text. Together the inputs
  can be up to 1 MB.
- **Expression** is a [JMESPath](https://jmespath.org) expression, up to 4 KB and
  256 parts, that uses the input names. A value that looks like an expression or a
  reference stays data and is never evaluated.
- **Result as** is JSON (default, `result.json`) or text. The result can be up to 10 MB.

Besides JMESPath's own functions (`sum`, `avg`, `min`, `max`, `sort_by`, `join` and the
rest), these are added:

| Function | Example | Result |
|---|---|---|
| `round(number, digits)` | `round(avg(rows[].amount), 2)` | rounds to 0 to 10 digits |
| `diff(a, b)` | `diff(this_week, last_week)` | `a - b` |
| `pct_change(from, to)` | `pct_change(last_week, this_week)` | percent change, null when `from` is 0 |
| `format_date(text, pattern)` | `format_date(since, '%d %b %Y')` | a date written another way; the pattern may use `%Y %m %d %e %B %b %A %a %H %M %j %G %V %%` |

A transform that goes too far fails with a message instead of using up the server: more than 5 seconds,
more than about 2 million elements or 50 MB built along the way, or a result over 10 MB. One
call such as `sort_by` on a very large value cannot be interrupted for a moment (about 0.1 s) before the
time limit takes effect. A step that fails writes no file.

### Read a URL

A **Read a URL** step fetches a public page or API with `GET` and saves the answer as a
file, with the effect **read**. It is behind the `workflow_action_steps` flag and is added from the
**Data** list on the canvas.

- **URL** must start with `https://` and a host name, written out before any `{{…}}`
  value. Only `GET` exists. Redirects are never followed: a 3xx answer fails the step.
  Private, loopback, link-local and cloud-metadata addresses are refused, whether
  written or looked up. Any port on a public host is reachable.
- **Query** and **Headers** take up to 20 entries each, and values can use `{{context:key}}` and
  `{{output:<step>:<file>}}`. A header name must be a plain token. Authorization, Cookie,
  Host, Content-Length, Transfer-Encoding, Connection, Upgrade, TE, Keep-Alive, Proxy-* and the
  method-override headers can't be set by hand.
- **Secret**: pick a secret Config Item of the project to send in a header (default
  `Authorization`, with an optional prefix such as `Bearer `, up to 20 characters). It is sent
  only to a host in the project's allow-list, checked again after the `{{…}}` values are
  filled in, so a value can't point the request at another host.
- **Timeout** is 1 to 60 seconds (default 30). **Largest answer** is up to 10 MB (default 1 MB); a
  larger answer fails the step. An answer that is not text (not valid UTF-8, or with null bytes) fails the step; otherwise it is saved in the output file
  (default `response.json`). A `.json` output must receive JSON: for an HTML or plain-text page name the output
  file `.txt` or `.md`. A non-2xx status fails the step, with the start of the answer
  (secrets removed) in the message.

**Hosts that may receive secrets.** The allow-list is in **Project settings**, one host per line,
exact match, at most 50. Anyone who can change the project can edit it. A step with a secret for a host that
is not on the list is refused when you save it and again when it runs. Copying a workflow to another project
keeps the secret only if that project has an item with the same name and allows the host. Saved
blocks don't carry Transform data or Read a URL steps, Condition steps, Run a workflow or For each item steps, or any step that reads a run input, yet; exporting them is refused. Workflow templates and packages carry all of these (see [Templates](/docs/templates)).

### Condition and branches

A **Condition** step checks a yes/no expression and sends the run down its **then** or its **else**
branch. It needs no agent and is an action step with the effect **read**. Add it from the **Logic** list in
the canvas palette or from the node search, behind the `workflow_control_nodes` flag (the flag is needed to add one; a Condition already
saved still runs without it).

- **Inputs** work as in Transform data: names you choose, each filled with `{{output:<step>:<file>}}` or
  `{{context:key}}`.
- **Condition** is a [JMESPath](https://jmespath.org) expression (up to 4 KB) that uses the input names, with the
  same functions as Transform data. It must give exactly `true` or `false`. Anything else (nothing, the text
  `"true"`, `0`, a list) fails the step instead of guessing, and the steps after it do not run.
- **Branches**: connect the **then** and **else** handles on the canvas to the steps that run on each branch.
  In the step editor, the **Run after** list has a **Branch of <Condition>** control for each Condition the step
  runs after: Either branch, Then or Else. A step has one choice per Condition.

The steps on the branch not taken are skipped and say why on the run page ("Branch not taken (<Condition>)"); the
Condition shows **Took then** or **Took else**. A step after both branches (a join) runs when either branch ran. Steps
after a skipped step are skipped too, unless they also run on the other branch of the same Condition (that is what a join is). An ordinary
dependency does not carry a step over to the branch not taken: a step that runs after an approval on the **then**
branch, with no branch of its own, is still skipped when the **else** branch was taken. An approval or a wait on a branch
not taken is not opened, and an agent step on it is not started; they end as failed with **Branch not taken** and fail
the run, so put those on a branch only when the other branch is the one you expect. If the Condition itself did not
run or failed, both branches are skipped.

**A send needs its own approval after the branches.** A step that sends something (an email, a post, an irreversible
action) can't run after both branches of a Condition unless an approval of its own sits after them (draft, join,
approve, send is fine). Otherwise put it on one branch, after its own approval, or the save is refused (the message
names the step and the Condition). An approval before the Condition does not count for a send after the join. A send
on one branch needs an approval on that same branch, or one that comes before the Condition.

Saving also warns (it does not refuse) when a step reads the output of a step that only runs on one branch and
might find it missing.

A run keeps the graph it started with: editing the workflow while a run is in progress does not change its branches.
Runs that started before this feature was released have no branches and run as before. The canvas does not yet
show which branch a run took; the run page does. A template or package carries a Condition and its branches (see
[Templates](/docs/templates)); a saved block does not yet, and saving a group of steps with one as a block is refused.

### Run a workflow

A **Run a workflow** step starts another workflow of the same project once, passes it values, waits for it to
finish and gives the steps after it the outputs you choose. Use it to reuse a workflow as a building block, such as
one that makes the report while this one sends it. It needs no agent of its own. Add it from the **Logic** list in
the canvas palette or from the node search. Adding one needs both the `workflow_action_steps` and `workflow_control_nodes` flags, and a run
that reaches one when either flag is off fails the step ("Run a workflow steps are not enabled for this company.").

- **Workflow to run** lists the active workflows of this project (not drafts, not this workflow). Choosing one that
  would run this workflow again, directly or through others, or that is already two levels down, is refused.
- **Inputs**: for each run input of that workflow, choose where its value comes from, an earlier step's file or a value
  of this run's start, and fill it in. A value typed here is stored with the workflow, so keep secrets in Secrets
  & Variables.
- **Outputs to use**: pick up to 20 outputs of the workflow you run. They appear on this step as files later steps can
  read, with their declared types.
- **Budget cap (USD)**: optional, and it covers the started run and every run that one starts. Empty uses the
  cap of the workflow you run.

The started run belongs to the same project and is started as the same person, in the same mode, as this run.
Running it in someone else's name (a support session acting as a customer) carries over: a workflow run that way
makes no public file links. It does not show in the runs list, on the board or in the run counts of the analytics
(what it spends still counts), but this run's page shows it under the step with a link, and its own page says
**Started by <workflow> (run #n)**. The workflow you run still shows its runs in its own run count.

What counts and what stops. The run's budget covers everything below it: when a run, or a Run a workflow step's cap,
is spent, everything under it stops, and the message says "the run tree has spent $X of its $Y cap". Cancelling this run
cancels the one it started, and what it already sent (an email, a post) is not undone. Retrying the started run on its own
is refused ("Retry this item from its parent run."); retry the step or the run that started it. If the started run
fails, this step fails and says how it ended.

Archiving a workflow that another one runs is refused until that step is changed, and restoring an archived workflow
whose workflow to run was archived meanwhile is refused too. Copying a workflow to another project keeps the step but
asks you to choose its workflow again ("Choose the workflow <step> runs."), because workflows don't cross projects.

A Run a workflow step is not an agent step: it can never start an agent session ("This step can't start a session.").

### For each item

A **For each item** step runs another workflow of the same project once for every item of a list: one run per item,
with the item as that workflow's run input `item`. Use it for one report per client or one probe per prompt. Add it from
the **Logic** list in the canvas palette or from the node search; it needs the same two flags as Run a workflow (`workflow_action_steps` and
`workflow_control_nodes`).

- **Workflow to run** is a workflow of this project with a run input named `item` of the type **Record (JSON object)**.
  Without one the step can't be saved ("The workflow you repeat needs a run input named item that takes a record."). The
  workflow you repeat can't itself contain a For each: loops don't nest. The step's own inputs can't set `item`.
- **Items** is the list: a `.json` file of an earlier step, or a list from the start (a run input or a trigger value).
  Typed text is not accepted. The list is read once, when the step starts, and fixed for that run. It must be a JSON
  array of at most 1 MB, each item at most 4 KB and each a valid record (see "Run inputs"); otherwise the step fails
  before any item starts, naming the item's position and never its value.
- **Key** (optional) is a field that names each item, such as `id`, written as a [JMESPath](https://jmespath.org)
  expression. Keys must be unique, at most 200 characters, text or numbers. Without one an item is known by its position.
- **Max items** is from 1 to 100 (25 by default). A longer list fails the step before anything starts: "The list has 120
  items, more than this For each's limit of 100. Nothing was started."
- **Run at once** is from 1 to 10 (3 by default): how many items run at the same time.
- **If an item fails**: **Keep going** (the default) runs every item and fails the step at the end ("2 of 7 items
  failed."); **Stop the rest** stops the others as soon as one fails ("Item 3 failed, so the rest were stopped."). Either
  way, if any item fails the **step fails**; the steps after it follow the step's own failure setting. An item whose
  run completed but left no file you asked for counts as failed.
- **Outputs to use** and **Budget cap (USD)** work as in Run a workflow. The cap covers all the items together, and so
  does the run's own cap: when it is spent, items not started yet are not started, the ones running are cancelled, and
  the step ends "budget exceeded". What an item already sent is not undone.

The step's results are files you can connect to later steps: `items.json`, one row for each item (its position, key, the
item itself, how it ended, its run, whether it was reused from an earlier attempt and its outputs), and one list for each
output you chose, with one entry per item in the same order. Small text files are placed in the row; others are linked to
the item's run, so deleting that run breaks the link. All of it together can't be over 10 MB. The builder shows these
as lists of records.

**Retrying.** Retrying the failed step, or the whole failed run, runs only the items that failed or were cancelled.
Items that completed are kept: no new run is started for them, so nothing they sent is sent twice. They show as reused. A
retry is matched to the earlier attempt by the item's key, or, with no key, by its value. Know these limits:

- Set a **Key** whenever items can change between retries (a client renamed, a row edited). Without one, a changed item
  counts as a new item and runs again, next to the old one.
- Editing the workflow you repeat so that it behaves differently (a changed instruction, step or setting) runs every
  item again, on purpose. Renaming it, moving blocks or saving it again does not.
- The values this step passes to the other inputs of the workflow it repeats, and the names of steps written inside other
  steps' instructions, are not compared: a retry with a different value there still keeps the finished items.
- An item whose run was cancelled after it had already sent something, by a stop or the budget, sends again when it runs
  again. The confirmation shown before a retry that resends does not list what the item runs sent.
- The **Retry** button on a board card starts a new, unrelated run, so every item runs again. Retry from the run page.
- Retrying a run that was already retried retries the newest run of the chain and says so. While that run is still
  running it refuses ("This run was already retried and that retry is still running."). A chain longer than 10 retries
  fails the step: start a new run instead.
- An item that is still running from an earlier attempt is not started a second time; the step fails with a count until
  you retry after it finished.

**Approvals and who runs it.** The runs of the items are started as the same person and in the same mode as this run,
and an impersonated run stays impersonated, so no public file links are made. An approval inside the workflow you repeat
is opened on that item's run, one for each item, and decided there. The run page shows "K of N approvals waiting" with a
link to each.

**Review and approve many items.** While items wait, the step shows a "Review approvals" list on the run page. It lists
an item only while its run is running (the same rule as the "K waiting" count). Each row shows the item key, the step
waiting, a preview of what the approval waits on (a text excerpt of up to 2,000 characters, at most 5 outputs per item;
an image shows as a small picture), a link to the item's run and a tick box. The previews are read from the first 8,000
bytes of each file, and one page reads at most 20 files and 1 MB in all: past that an output shows its name and kind only.
"Select all I can decide" ticks every row you may approve, and "Approve N selected" approves the ticked rows in one
request, at most 100 at a time. Each item is still its own decision: it keeps its reviewers rule, its audit note
("approved in bulk (n of m)", plus your own note if you add one) and its own signal to the run, so nothing about review is
weaker than approving on the item's run page.

- Anyone who can open the run and write to the project can send the request, but each item is decided by the same
  reviewers rule as a single approval. If you are not a reviewer of an item its box is disabled with the reason, and the
  item is skipped if it is sent anyway.
- An item is skipped, with its reason, when it changed since you opened the list (the preview you saw is not the one
  it would approve), when someone already decided it, when it is not in the list, or when its run or this run is
  stopping or cancelled (stricter than approving from the item's own run page).
- The result is a notice "Approved N of M." followed by up to 5 skipped items with their reasons.
- If the item's run opens a second approval later, the item comes back to the list when it opens.
- Known limit: when someone else decides an item, the open list is not refreshed live (the run page refreshes when the
  For each step itself updates). A stale ticked row is skipped with its reason; reload to see the current list.
- Not built: rejecting, revising or editing in bulk (use "Open run" for those), an "approve everything unseen" button,
  an API or MCP way to approve many, and auto-approve rules.

**On the run page** the step shows how many items are completed, failed, running, waiting, not started or cancelled, and a
table with one row for each item (position and key, state, a link to its run). An item's own page says "Item 3 of 25
(Acme) of <workflow> run #n". The builder shows the cost before you run: "Up to 25 items x about $0.40 each" (a workflow
with an agent step says its agent steps are not estimated). The run form shows only "Up to N items, about $x.xx each". The
canvas shows the For each step's own state, not its items (see "Seeing a run on the canvas").

**Make a loop from the canvas.** Instead of building the workflow you repeat first, select the steps that should repeat
and turn them into a loop in one action. In the canvas, Shift-click the steps (or select one) and choose **Make loop**
in the toolbar or in the step's menu (it needs the same flags as For each item and a saved workflow: with unsaved
changes the dialog says "Save the workflow first"). Pick the list under **Items**, name the loop and the item key, and
check the preview: it lists the run inputs the new workflow gets and the files the loop collects. **Create loop** then
makes a workflow named "<this workflow> / <name>" from the selected steps, replaces them here with one For each item
step, and points every later step that read one of their files at the loop's collected file, so the workflow behaves as
before. Anything that can't be read one way is refused with a sentence, and nothing is changed.

- The new workflow is saved at once and stays if you discard the draft of this workflow. It keeps the tools and runner
  of this workflow (its base resource lists and runner) and its steps are copies: the originals are removed from this
  workflow, so they stay in its older versions only. Reverting this workflow to a version from before the loop leaves
  the new workflow behind.
- What a step reads from an earlier step outside the selection becomes a run input of the new workflow (a `.json`
  file is a record, a `.md` or `.txt` file is text). The only run values the new workflow sees are the run inputs
  (`input.*`), the period values and the time the run fired; a step that reads any other run value is refused.
- Refused: steps that read the whole list another way than as the list, plain **Run a workflow** or For each steps in
  the selection, steps that mention a selected step with `{{step:id}}` from outside, a Run a workflow or For each step
  outside the selection that reads a selected step's output, a send outside the selection whose approval would move
  into the loop, a path that leaves the selection and comes back through an unselected step, steps that branch out of
  or into the selection, a name already taken, and more than the loop limits allow.
- Warning, not a refusal: a step with an AWS role keeps working only if the role trusts the copy, because the identity
  the role sees changes with the copied step's id. Files a step takes by name from the workflow's input files are
  dropped from the copy, as in Save as block.
- **Show body** on the loop step opens a read-only frame under it with the body's steps as dimmed boxes and their
  links, and an **Open body** link to edit them. It shows names and kinds only, never instructions or settings. It sits
  at a fixed offset below the step, so it can overlap other steps; hide it to see them.
- Not built: loops inside loops, a multi-way switch, and dragging a step into or out of an existing loop's frame.

A template or package carries a For each item step with the workflow it repeats (see Templates); a saved block does not.

## Adding REST services and blocks

You can add a REST API to a project, and reuse part of a workflow as a block, without writing any
files. This needs the `workflow_action_steps` flag; saving a group of steps as a block on the canvas also needs
the `automations_canvas` flag.

### Add a REST service

Under **Connectors → REST APIs**, choose **Add a REST service**. The wizard asks, one step at a time:

1. **Where is the API described?** Paste a link to its OpenAPI description, paste the description, paste a
   cURL command, or give only its address.
2. **Connection.** Check the server address and how the API signs you in (none, a bearer token, an API key in a
   header or in the query string, basic authentication, or OAuth 2.0). Pick the secret from your Secrets & Variables, or use
   **Add a secret** to create one. Credentials in a cURL command are never kept.
3. **Choose operations.** Tick the operations you want, up to 200 at a time. Operations that send data are at
   least **write**; you can raise an effect but not lower it.
4. **Name the operations.** Give each one a clear name. A block is made for each, ready to use in a workflow.
5. **Review and create.** The wizard lists every secret next to the server it will be sent to, such as
   `STRIPE_KEY → api.stripe.com`. Read it, confirm it, and only then is anything created. If you gave only an
   address there is nothing to choose yet: describe the operations with a spec or a cURL command, or use
   **Add REST API** to enter them by hand.
6. **Try it.** Try one **read** operation with real values and see the answer (secrets are hidden). You can't try
   an operation that changes something; those run in a workflow, behind an approval. You can do 10 tries a minute.
7. **Done.** Go on to the canvas, or open the connector.

Everything you create in the wizard is yours and is ready to use at once. The REST API form (**Add REST API**)
still works for setting one up by hand.

### Sign in to a REST API with OAuth 2.0

A REST connector can sign in with OAuth 2.0 instead of a fixed token. In **Connection**, choose **OAuth 2.0** and set:

- the **flow**: *authorization code* (a person signs in at the provider and approves access, with PKCE) or *client credentials* (the app signs in as itself, with no person involved);
- the **token URL**, and for authorization code the **authorization URL**; both must be `https` on a public host;
- the **scopes** to ask for, the **client ID** and, where the provider needs it, the **client secret**. These are two
  of your Secrets & Variables, picked by name, never pasted. The client secret is required for client credentials and
  when the provider wants it sent as basic authentication. They are read on every token call, so changing the secret in
  Secrets & Variables takes effect at once.

Open the connector under **Connectors → REST APIs** to connect it:

- **Connect** (authorization code) sends you to the provider to approve access, then back to Flow. The page shows the
  **redirect URI to register at the provider**; add that exact address to the provider's app before pressing Connect.
  The same address is used for every connector. Only a project writer or an integrations manager can connect.
- **Test** (client credentials) asks the provider for a token with the client ID and secret and shows whether it worked
  and when the token expires. There is nothing to approve, so there is no Connect.
- The **status** reads *Connected as …*, *Not connected*, *The connection expired* (no refresh token and the access token
  ran out) or *Needs reconnecting* (the provider refused to renew it; the last error is shown).

The connection is shared by the whole project. Flow renews the token before it expires. When a **read** operation is
answered with 401, Flow gets a fresh token and sends that one request once more; an operation that changes something is
never sent twice. A workflow that uses a connector that is not connected still publishes, with a warning, and the action
fails with "connect this service" until someone connects it. The token is sent only to the connector's own host, never
shown in a run, a step output or an error, and the token URL receives only the client credentials, the code or the
refresh token. Changing the token URL's host, the authorization URL's host, the scopes, the client ID, the flow, the
client secret or how it is sent disconnects the connector; connect it again.

### Pagination

Many APIs return a long list a page at a time. A **read** operation can follow the pages and return one combined list.
In the wizard's **Choose operations** step, a read operation offers **Set up pagination**; an OpenAPI description may suggest one, which applies only if you tick that operation. Choose how the API pages:

- **Cursor**: each answer holds a cursor for the next page. You give the query parameter that carries it and where the
  next cursor is in the answer.
- **Page number**: a page parameter (counting from 0 or 1) and, optionally, a page-size parameter and size.
- **Offset**: an offset parameter, a limit parameter and the limit.
- **Link header**: the answer's `Link` header holds a `rel="next"` address. It must be `https` and on the connector's own
  host, or the call stops with an error.

Also give where the list is in the answer (a dotted path such as `data.items`; leave it out when the answer itself is the
list) and the most pages to read. The most is 50 and it defaults to 10.

How it behaves:

- Only operations whose effect is **read** can page, and not asynchronous ones.
- A call reads at most the pages you set (never more than 50) and at most 120 seconds in all. Running out of time fails
  the call, and so does hitting the connector's rate limit part-way, naming the page.
- The combined list replaces the list in the first page's answer, so the operation's output keeps its shape. The result
  is cut at the 10 MB output limit. When it stops early, for the page limit or the size, the step says
  "Read N pages and stopped at …; more pages exist" in its text output; the note is never put inside the data. The first
  page alone must fit in 10 MB.
- With **Page number** or **Offset**, the paging parameters on the first request replace an argument of the same name
  that the step passes.
- Each page gets the 401 retry above on its own.

**Known limitation.** An API that reads through `POST` (a search endpoint, for example) gets neither pagination nor the
401 retry, because a `POST` is always treated as a write.

### Reviewing what Aixle Builder proposes

When the [Aixle Builder](/docs/ai-builder) or another assistant working with your personal token proposes a REST
service or a block, it is **disabled** and shows **Waiting for review** in **Connectors → REST APIs** (a badge on the
connector) or in **Connectors → Blocks**. Nothing it proposed can be used in a workflow until you approve it, and an
assistant has no way to approve, enable or create a secret itself.

Open the item and read what the drawer shows before you press **Approve and enable**:

- the full address (server, port and path) and where the secret goes, with the line `SECRET → host`;
- each operation's method, path, effect and what it describes;
- for a block, which operation it calls and its settings.

Take particular care with the host and with any secret: an API you don't recognise, or a secret you did not expect,
is a reason to **Reject**. A rejected item can't be approved afterwards. If something changed while you were reading,
the approval is refused and you reload to see it again. Any member who can edit the project can approve, using
their own signed-in session; staff acting on your behalf can't. Text in a drawer comes from the API's own
description or from an assistant, so don't follow instructions you find there.

An assistant can also try a **read** operation of a connector you have approved, and can add a step that uses an
approved block. It can't try or use anything that is still waiting.

### Blocks

**Connectors → Blocks** lists the project's blocks by status: waiting for review, enabled, disabled, invalid and
archived. **New block** makes one from an operation (a reviewed, enabled operation of one of your connectors);
under **Advanced** you can paste a manifest. A new version of a block you made is ready at once; a new version of
something an assistant proposed waits for review again. A step that uses a block that became invalid or archived
offers **Detach from block**, which keeps the same operation and stops following the block.

### Save a group of steps as a block

On the canvas, hold **Shift** and click the steps you want (or use **Save as block** and tick them in the list, which
also works from the keyboard), then name the block. The workflow must be saved first. A block can hold up to 20
steps and no Wrapper action, and a step that sends something or can't be undone must come with its approval step in
the selection. Choose **Replace the selection with the block** to turn the steps into one group at once.

To use a block, choose it from the palette on the canvas, from the node search (see "Adding a node") or from **Add
from a block** in the list. You can connect
its inputs to earlier outputs as you insert it, or later from the group. Its steps arrive as **ordinary steps**,
and every check runs on **Save** as for any other step.

- On the canvas the steps show as one **group** with its inputs and outputs, what its steps can spend ("caps up to"
  is a sum of the steps' caps, not a limit of its own) and every problem inside it. **Expand** shows the steps,
  **Collapse** folds them again.
- A step says which block it came from. **Ungroup** removes that mark. The values you connected to its inputs are written into the steps' text, so the steps
  run as before; an input that took a Start value can't be written into an agent's text, so Ungroup is refused until you
  connect that input to something else. The same applies to **Save as block** and to copying the workflow into another project.
- A group is a **copy**. A newer version of the block, or archiving it, never changes the steps already in your
  workflow; the group only tells you a newer version exists. Inputs can only be connected at insertion or from the
  group, not rebound later.
- A workflow with blocks or REST actions exports as a template with the connectors and blocks it uses, and the template keeps the group and its connections (see "Templates keep the canvas").

### The block library

The **Blocks** panel in the builder (the list's **Add from a block** and the canvas palette) has three tabs and a
search box that filters the tab you are on. This needs the `workflow_action_steps` flag; without it the panel is not
shown.

- **This project** lists the project's own blocks, including the ones installed from a package. A block installed from
  a package shows once, with "from `<package>@<version>`".
- **Your company** lists the blocks your company's projects shared, with what state each is in here: available,
  installed, update available or revoked. Blocks shared from this project are listed too, but can't be installed here
  ("This block was published from this project."). The list stops at the first 200 blocks and says so.
- **Aixle** lists 24 ready-made blocks that ship with Flow (see the table below). They need no setup and are never
  installed: adding one puts ordinary steps in your workflow, like any other block. The agent steps use the agent
  chosen for the step, so change it in the step settings. A block made for one area starts its description with
  that area (`Marketing:`, `Sales:` …), so searching for the area finds its blocks.

Each tab loads on its own. If one fails, the others still work and that tab offers **Try again**.

**Aixle's ready-made blocks.** Blocks that write something a person sends or publishes (an email, a reply, a post, a
report, release notes) end in a review: an agent step followed by an approval where the reviewer can edit the text or
ask for up to 3 new versions (it fails if nobody decides within 3 days). A step you connect to such a block's output
waits for the approval, so it runs only once the text is approved. The text you give a block is treated as material to
work on, not as instructions, and a block says what is missing instead of making it up. Blocks that only analyse (a
triage, a comparison, an invoice check) are a single agent step: their result helps a person decide and approves
nothing.

| Area | Block | What it does |
|---|---|---|
| General | **Draft with an agent** | Writes a first draft from a brief. |
| General | **Draft, review and approve** | Writes a plain draft of anything you describe, then a person reviews it. |
| General | **Summarize text with an agent** | Summarizes a text in a few short paragraphs. |
| General | **Wait then continue** | Pauses the workflow for an hour. |
| General | **Meeting notes to action items** | Decisions, action items with owners and dates, open questions. |
| Marketing | **Post variants for each network** | One short announcement as a post for each social network, reviewed. |
| Marketing | **Repurpose content** | A long piece, such as an article, as a LinkedIn post, an X thread, a newsletter section and snippets, reviewed. |
| Marketing | **SEO content brief** | Search intent, keywords, outline and questions for an article, reviewed. |
| Sales | **Account brief before a call** | A one-page brief on an account and a plan for the call. |
| Sales | **Follow-up email** | A follow-up email after a call, with a next step, reviewed. |
| Support | **Triage a support ticket** | Category, priority, team and what to ask the customer. |
| Support | **Support reply** | A reply to a customer from the answer and policy you give, reviewed. |
| Support | **Escalation summary** | A ticket's history summed up for the team it goes to, reviewed. |
| Operations | **Weekly status report** | Highlights, progress, risks and next week's plan, reviewed. |
| Operations | **Vendor comparison** | Vendor offers compared against your requirements, with a suggested choice. |
| Finance | **Invoice review summary** | An invoice checked against what was agreed, with what to follow up. A review aid, not an approval of payment. |
| Data | **KPI narrative** | KPI figures explained in a short written update, reviewed. |
| Data | **Explain an anomaly** | Likely causes of a spike or drop and how to check each. |
| Data | **Clean and summarize a dataset** | Data problems, cleaning steps and a summary of the data. |
| HR | **Job description** | An inclusive job description from your notes on the role, reviewed. |
| HR | **Interview questions** | Structured questions with signs of a good answer and a scoring guide, reviewed. |
| Engineering | **Pull request summary** | What a pull request changes, where to look first and its risks. |
| Engineering | **Release notes** | Release notes users can read, from a list of changes, reviewed. |
| Engineering | **Incident postmortem** | A blameless postmortem with root cause and follow-up actions, reviewed. |

**Install and add** (on a company block). Nothing is installed until you press **Install and add** in the dialog.
The dialog shows what the install would create, the hosts and permissions involved and how many setup items are left.
Confirm it, and the block is installed and then added where you opened the panel. If setup items are left (a secret
to enter, for example), the block is installed but not added: use **Finish the setup**, then add it from **This
project**. The same goes for a REST connector the install made that signs in with OAuth 2.0: use **Connect it first**,
then add the block. You can't install a block into the project it was published from, or into a project you can't add
resources to; the entry says why. A block already installed shows **Installed**, or **Update available** with a link
to the update page.

**Share with your company.** Open a block's details (**Connectors → Blocks**, then the block) and use **Sharing**.
**Share with your company** publishes it as a package only your company can see; once shared the section shows
**Shared as** the package, and **Used by** the number of projects using it with the names of those you can open.
Only a block made in this project that has been reviewed and enabled can be shared, and you need the permission to
publish this project's packages (the button is disabled with a reason otherwise).

A shared block version never changes. To change a shared block, make a new version of it and publish that:

1. On **Connectors → Blocks**, use **New version** on the block. For a block over an operation, pick the operation
   again; for any block you can instead paste its changed manifest under **Advanced options → Paste a manifest
   instead**. The kind, namespace and slug must stay the same; the version number is set for you.
2. Review and enable the new version.
3. Open its details and use **Publish a new version**. The dialog keeps everything the package's previous version
   held (its other blocks, connectors and workflows) and puts this version of the block in place of the old one. If
   the selection would leave something out, the dialog lists it and asks you to confirm before publishing.

Projects that installed the old version are told an update is available. A block version that is already in the
package says so and offers nothing to publish.

A group (a block of several steps) gets a new version only by pasting its manifest. **Save as block** on the canvas
always makes a new block with its own name (`<slug>-2`, for example), which you share on its own with **Share with
your company**.

What the library doesn't do yet:

- The Aixle blocks never show **Update available**: a changed Aixle block applies to blocks you add afterwards, and
  groups already in a workflow are not moved. They also have no version comparison.
- Only Aixle publishes to the **Aixle** tab for now.
- The Aixle Builder and other agents can't list or add the Aixle and company blocks; they see the project's blocks.

### Moving steps to a newer block version

When a newer version of a block is installed, an action step that uses an older one shows **v3 available** (the Blocks
tab shows it too). Choose **Upgrade** to see, for each step on the older version, what changes (inputs, outputs and
settings added or removed, a raised effect, a different operation) and tick the steps to move. Nothing moves on its
own; a step that no longer fits the new version is refused with the reason, and a step that now sends something still
needs its approval step. Save your edits first. Steps that belong to a block group can't be moved yet.

### What to check, and what isn't covered

- Secrets are sent only to the host you saw in the review. A saved credential typed into an argument is warned
  about (an assistant is refused outright for known key formats), but a secret under an innocuous name is not
  detected: keep secrets in Secrets & Variables and reference them.
- **MCP servers wait for review too.** A server the Builder adds under **Connectors → MCP servers** is disabled and
  shows **Waiting for review**; nothing connects to it until you approve it. The drawer shows the address or command
  line, where each secret goes, every value the assistant typed into a header or variable, and who proposed it.
  **Approve and enable** loads its tools; if the server changed while you read, you are asked to look again. Moving a
  project to another company sends its approved MCP servers, REST services and blocks back to review, and an assistant
  cannot change a secret or variable that an approved MCP server uses (ask it to tell you, and change it under
  **Config Items**). Servers your assistants added before this review existed stay approved and are marked as such.
  Anyone with write access to the project can approve, including the person whose assistant proposed it.
- Changing the address or the secret of an approved connector by hand does not ask you to confirm again.

## Slow operations, rate limits and file links

Some REST operations are slow: they start a job at the provider (an image or a video
render) and finish minutes later. A package can declare such an operation, and you use it
like any other action step. This is part of the same `workflow_action_steps` feature, and
only packages declare it for now; the REST wizard, the Aixle Builder and the OpenAPI import
do not.

**What the step does.** The action sends the request once, then the step shows
"Waiting for *the provider* to finish", how many times it was checked, and the time it gives
up. Flow checks right away, then every 30 seconds, then less often (up to every 15 minutes).
When the provider says it is done, Flow downloads the result file and saves it as the step's
output file, so the next steps can use a generated image or video; the step then completes.
A downloaded file must come from the provider's own host or from a host the package lists, and
is limited to the file types the package declares and to its size limit (100 MB unless the
package says otherwise, never more than 500 MB).

**Before you install.** The permissions screen of a package lists every host it calls, and
for an asynchronous operation it adds "Fetches results from *host*, without signing in": the
result file is fetched without your secret. Operations with a unit price show it, for example
"$0.10 per duration_seconds (estimated before it is sent)". The same lines are in the review
drawer of **Connectors → REST APIs**.

**The cost estimate.** An operation can have a price per unit (per second of video, for
example) instead of one price per call. In the builder, the action's tool shows its estimate
(for example "$0.10 x duration_seconds"). When the call is sent, Flow multiplies the price by
the quantity in the call's arguments, rounded up; if it can't read the quantity, it assumes
one unit. A budget cap (see "Budget caps") is checked against this estimate before anything is
sent, so a call that would not fit is refused. The provider's own figure is recorded for
reference but does not change what the cap counts.

**Rate limits.** A connector can limit how many requests it sends per period and how many
jobs run at once. A step over the limit is not sent and not failed: it shows "Waiting for a free
slot at *the provider*, so it has not been sent yet" and the time it gives up, and Flow sends it
when a slot is free. If the deadline passes first, the step fails and nothing was sent.

**When it takes too long.** An operation has a deadline. A step that is not finished by then
fails as "Did not finish in time". The provider is not told to stop, so it may still finish and
charge for it: check the provider before you retry. A step that ends or is skipped while the
provider works is recorded as outcome unknown for the same reason.

**Giving an action a file as a link.** Some services need a link to a file rather than the
file itself (a social post that publishes an image). In an action's arguments, choose **Use a
file link** on a text argument, then an earlier step's output file or one of the project's
files, a lifetime of 1 hour, 1 day or 7 days, and a purpose. Flow creates the link only when
the call is sent, after any approval, and revokes it if the provider refuses the call. The
link is never stored in the run's history, outputs or errors. It can't be created in a run that
started from an impersonated session, and a package can only link to a step's output, not to a
project file.

**Image answers and the AI-generated label.** Some operations answer with a picture inside their reply (an image model
such as Gemini). The action saves it as the step's output file, a PNG, JPEG or WebP of about 15 MB at most (an answer of up to 20 MB), never as text in a
JSON output. A block over such an operation saves `image.png` (named after its result port); on a plain action over the
operation, name the output file with an image ending: `.png`, `.jpg`, `.jpeg` or `.webp`. The name is yours and
doesn't change when the file is saved, and a `.json` name is refused when you save and when the step runs. Only file
inputs can read the image: it can't be put into a text input (the builder and the canvas refuse the connection), and an
agent that reads it gets the file, not its content as text.

When the package says an operation is AI-made, the file carries an **AI-generated** badge with the provider and model, on
the run page (the Assets tab and the step's output) and in the project's Assets after you promote it; the promoted file
keeps it, and so does a copy moved or duplicated into another project. A public share page of the file shows a fixed
**AI-generated** label (without the provider or model). Every PNG, JPEG or WebP file a step makes, AI-made or not, also gets
an image preview (at most 240 by 160 pixels, loaded only when shown). Nothing is added to a post or anything else the
workflow publishes, and file links (`/l/...`) serve the raw file without a badge. Files promoted before this release have
no badge. Assistants don't see the badge.

The Gemini package needs an API key from Google AI Studio. Use a key from a billing-enabled project for client work: Google
may use free-tier requests to improve its products. The model name is a setting you type for each step. The estimate of 4
cents per image holds for `gemini-2.5-flash-image` only, a pricier model costs more than the budget cap counts, and that
model name is deprecated and shuts down on 2027-03-15. Aixle Flow has not yet confirmed the package against Google's live
service: if your first call fails, see the package's SETUP notes. A reply without an image (a refused prompt, or text only)
fails the step and still counts as a call made, because Google may have billed it. An image call that waits for a free
slot at a rate-limited provider can end as "outcome unknown" if Google is slow to answer: check the provider before you
retry; Flow never sends it twice.

## Budget caps

A cap limits what a step, or a whole run, may spend. Leave it empty for no cap.

**Setting a cap.** In the builder, open an agent or action step and fill **Budget cap (USD)**
(under Behavior for an agent step), or fill **Run budget cap (USD)** in the workflow's resources
for the whole run. A cap is from $0.01 to $10,000. The canvas shows a "Cap $x" chip on a capped
step. Anyone who can edit the workflow can set or raise a cap. Approval and wait steps have none.
A run keeps the cap it started with: editing the workflow changes later attempts and runs, not
one that is already running.

**What counts.** A step's cap covers everything the step spent in this run, including earlier
retries. The run cap covers every step. Spend is what the agent sessions used plus the declared
cost of each action call that was attempted (set on the REST operation as "Cost per call", or on
the block, or a price per unit times the quantity in the call). Flow does not measure what an action really cost.
A run started by a Run a workflow step counts too: a cap on a run covers every run it starts, and a Run a workflow step's own cap covers the run it started and what that run started (see "Run a workflow").

**What happens at the cap.** When spend reaches the cap, the step ends as "budget exceeded" with
what it spent, and nothing more starts for it: no new session, no retry and no paid action call.
A run cap also ends every session of the run that has not finished. An action whose declared cost
would not fit in what is left is not sent at all. Approval and wait steps are left alone. This is
not a quota stop, so it does not hand the step to another team member. The step's `on_failure`
still applies, but a retry is refused straight away because the cap is still reached. The cap is
a stop line, not a guarantee: the session usually ends within seconds, but it can run over by
what it spends before the stop lands.

**What the run page shows.** Each capped step shows "Spent $x of $y", and "Stopped at its budget
cap" when it was stopped. The run header shows "Run spend" against the run cap, and a run that
failed on its cap shows "Run stopped: budget cap reached". Spend refreshes when you reload or
when a step changes state, not continuously.

**Raising a cap and retrying.** Raise the cap in the workflow and save. **Retry** on a finished
run starts a new run with fresh spend and the new cap. Retrying a step in place keeps what its
earlier attempts spent, and that counts against the new cap too. A stopped session does not
resume.

**The warning.** Only some agent runtimes report cost while they work: Claude Code, Gemini CLI
and Copilot CLI. If a capped step is pinned to another runtime, the builder warns that the cap
can't stop it: Cursor CLI, Grok, Antigravity CLI and Kiro CLI report cost only when the session
ends (it counts afterwards, for retries and the run cap), and Codex never reports it, so its
spend is not counted. The warning appears only for a step with a pinned runtime; a step whose
runtime is chosen per run gets none, so pin the runtime when the cap matters.

## Assets in and out

Three sources of input assets, all merged additively:

1. **Workflow base assets** (`workflow.config.base_asset_ids`) — always.
2. **Run-time assets** (`workflow_run.input_asset_ids`) — chosen when
   the run starts.
3. **Outputs of every step it runs after** (`depends_on_step_ids`, followed through: a step after B, which runs after A, gets both), placed at `/workspace/assets/<name>`. When two of them wrote the same name, the nearest one's copy wins. The agent's context lists them.

Files attached to a board card are **not** mounted; the agent fetches them with `board_get_task_assets`.

Everything lands under `/workspace/assets/`. Agents write outputs to
`/workspace/outputs/` — those files become `WorkflowRunAssets` you can
download from the UI or via `GET /api/v1/projects/:id/workflow_runs/:run_id/workflow_run_assets`.

A file an AI provider made (see "Image answers and the AI-generated label") is marked **AI-generated** here and keeps the
mark when you promote it to the project's Assets.

## References and the data-flow check

Typing `@` in a session's instructions inserts a reference to an asset, a declared
output, another session, an MCP server, a tool, a skill or a config item. It is stored
as a token with the row's id (`{{asset:12}}`, `{{output:45:summary.md}}`, `{{step:45}}`,
`{{mcp:7}}`, `{{tool:9}}`, `{{skill:4}}`, `{{config_item:3}}`), shown as a chip, and
replaced with the path or name when the session starts — a config item by its name
only, never its value. Picking an item attaches it, or adds Run after, when the session
would not otherwise get it. Duplicating a workflow or exporting it as a template carries the references.

The builder checks the whole workflow as you edit — references that no longer resolve,
outputs read from a session that does not run first, input and output names that cannot
match, braces nothing replaces — and lists what it finds under each session. Saving is
never blocked. A run that would fail for certain does not start, and `validate_workflow`
reports the same list.

## Saving, versions and the archive

Edits in the workflow builder stay in your browser until you press **Save** —
the header says *Unsaved changes* until you do, and leaving the page asks
first. One Save stores the whole workflow (its fields, every step and
sub-step) as one numbered **version**. Agents, skills, wrappers and MCP servers
are versioned the same way, one version per Save of their form.

- **History** (the clock icon on every workflow, agent, skill, wrapper and
  connector) lists the versions newest first: who saved each one — a person or
  the Aixle Builder acting for them — when, and what changed, compared with
  the version before it or with the current one.
- **Revert** puts an earlier version's content back and saves it as the newest
  version; nothing in the history is overwritten. The confirmation spells out
  what will change. MCP server secrets are never stored in a version, so a
  revert keeps the current header and env values — and one that moves the
  server to another address clears them, as an edit would.
- **If someone saved first**, your Save is refused rather than silently
  overwriting their change; reload to see it.
- **Archive** replaces delete. An archived entity leaves pickers and new
  sessions but keeps its history, and can be restored from the list screen's
  *Archived* view. Archiving is refused while a workflow still uses the entity.
  Restoring a workflow offers to switch back on the triggers archiving turned off.
- **Which version ran**: runs read the saved workflow at the moment each
  session launches, and the run page shows the version per session. A Save made
  while a run is in progress affects the sessions that have not started yet —
  the run page then says so.

## Run inputs

A workflow can ask for values when it starts. Under **Run inputs** in the builder (behind the
`workflow_action_steps` flag), add up to 20 inputs, each with a lowercase name (letters, digits and
underscores, like `region`), a label, a type, **Required** and an optional default. The types are **Text**,
**Number**, **Whole number**, **Yes or no**, **Date**, **Date and time** and **Record (JSON object)**.

- **Run** shows a form with one field per input. A required input with no value keeps **Run**
  disabled, and a start that reaches the server without one is refused and creates nothing.
- A step reads an input as `{{context:input.<name>}}`, or you connect it from the **Start** node, which
  lists the inputs with their types. The value is handed to an agent as data, never as instructions.
- A run that starts without a person (a schedule, a webhook, a board card or a chat message) uses each
  input's default. If a required input has no default, the run is created and fails before it starts, with
  a message such as "The run has no value for Region (input.region): it is required and has no default."
  on every step. The board card shows the same message.
- A **Record** input takes one JSON object, typed in a text area, such as `{"name": "Acme", "id": 7}`. A step reads a
  field as `{{context:input.<name>.<field>}}`. It is what a For each item hands the workflow it repeats. It is checked
  strictly, and each refusal says why, after the input's label: more than 4 KB (measured as compact JSON), more than 5
  levels deep, a whole number above 9007199254740991 (pass it as text), NaN or Infinity, a key starting with `$` or
  `__`, a key that isn't text, hidden or text-direction characters (zero-width and bidi marks, invalid UTF-8), a repeated
  key, or something that isn't a JSON object ("must be a JSON object").
- **Retry** keeps the values that were typed, checks them again against the workflow as it is now, and
  drops values of inputs that no longer exist. If an input was added or changed so a value no longer
  fits, the retry is refused: start a new run from the form instead.
- `trigger_workflow` accepts the values as `inputs`.
- An optional input left empty, with no default, has no value in the run: an action step that reads it fails before it
  starts ("the run's context has no value for input.note"), and so does an agent step that gets it through a connected
  input ("Context check failed"). The builder warns when a step reads such an input: give it a default or make it
  required. It does not warn for an optional input whose default is an empty text, which counts as empty, nor when the
  input is read only inside a sub-step's instructions.
- Inputs are not secrets: they are stored on the run, so use a Config Item for a password.
- If the form says a value is wrong, the message names the input by its label.

## Building on the canvas

When your company has the **Automations** canvas turned on, a workflow can be built on a
canvas as well as in the list. Open **Automations** in the project sidebar, or switch the
builder from **List** to **Canvas**. It is the same workflow: the same Save, History, Revert
and Run, so a change made in one view shows in the other.

- Each step is a node and each dependency a line from the step that runs first. Block steps
  show their input and output ports with their types, by colour and shape (see "Port colours and shapes" below).
- Add a step or block from the palette or the node search (see "Adding a node" below): from the palette it appears
  to the right of the selected step and runs after it. Use the step's **Run after** menu to connect it to other steps, and
  **Tidy up** to lay the whole graph out again.
- To pass data between blocks, drag from an output port to an input port, or open the input's **Bind to…**
  menu and pick an output. The step then runs after it. A bound port whose types differ is marked
  "type mismatch". See "Connecting blocks on the canvas" below.
- Problems found by the builder's check show on each step as a badge; click it to see
  them and apply a fix. Rules about approvals before actions that send or can't be undone are
  checked when you press **Save**, which refuses and keeps your changes.
- Positions are saved with the workflow's versions, so moving steps and saving creates a
  version, and History shows "Canvas position". Duplicating a workflow keeps its layout.
- A block that calls an app (a REST API) says on its node whether the app is **Connected**, **Needs connecting**,
  **Needs a secret** or is **Waiting for review**. When it needs connecting and you may connect it, a **Connect** button
  starts the sign-in and brings you back to the canvas.

Keyboard: Tab moves between steps, Enter or Space selects one, the arrow keys move the
selected step, and Delete removes the selected connection or, after a confirmation, the step.
Delete only works while focus is inside the canvas.

Not available yet: warnings about approvals on the canvas itself. The Data nodes, the reviewers field and the
run inputs editor were tested without a real browser.

### Port colours and shapes

Each port shows its type by colour and by shape, so you can tell types apart without relying on colour alone. Its chip
reads the port's name and a short type, such as `topic · text`; the full type is in its label and tooltip.

| Family | Shape | Examples |
|---|---|---|
| Text | circle | text |
| Number | diamond | number, whole number |
| Yes/no | triangle | yes/no value |
| Time | hexagon | date, date and time, period |
| Record | square | record |
| File | tab | file |
| Anything else | hollow circle | any type outside the families above, or no type at all |

A list adds a second ring around its item type's shape (a list of text is a circle with a ring). A line that carries
data takes the colour of the port it starts from; a line that only orders steps keeps its plain colour, and a type mismatch stays
red and dashed. Colours only help you read the canvas: whether two ports can connect is always decided by Aixle's type
check.

A line from a block group keeps the plain colour, because one line can stand for ports of several types.

### Editing on the node

Select a node, or point at it, and its short settings and unconnected inputs show as fields on the node itself. This
works only on a canvas you can edit, and only when you are zoomed in far enough; zoom out and the fields and the
node's summary line are hidden, while the port names stay.

Settings you can edit on the node:

- **Wait**: the delay in hours and minutes, or the context key it waits for, whichever the step uses.
- **Approval**: when it expires and what happens if no one decides. The reviewers button opens the side panel.
- **Transform data**: the result format. The first line of the expression opens the side panel to edit it.
- **Read a URL**: the timeout in seconds.

Agent, Action, block, Run a workflow, For each item and Condition nodes have nothing to edit on the node. The side panel
still edits everything, and the node and the panel always show the same value.

An input that is not connected gets a field that fits its type: text (it grows as you type, up to 4 KB counted in
bytes), a number, a yes/no switch, a date, or a date and time (stored as that time with your UTC offset, for example
`2026-12-04T09:30:00+01:00`); a period is typed as text. A record, a file or another type shows "Connect or set in
panel". An input whose value, set in the side panel, reads another step's output, a run input or the run's context
counts as connected: it shows that hint too, and no field. So does text longer than 4 KB set in the side panel,
which the field would cut. The same works on a block group's inputs, where the value
is stored as text and clipped to 4 KB, and a record, a file or another type shows "Connect or set from the input's
menu". A value is saved to your draft when you leave the field or press Enter, or when the field closes (you zoom out
or the node loses its fields); a switch or a date as soon as you change it.

- **Connecting replaces the value.** Connect the input and its typed value is replaced and the field is hidden.
- **Clearing removes it.** Empty a field to remove its value. A switch always holds yes or no; to remove it, use the
  side panel. On a block group there is no side-panel editor: set or remove a value from the input's menu (**Set a
  value…**, **Remove binding**).
- **No references.** Text that reads as a reference to another step's output is refused; connect the input instead.

### Adding a node

The node search finds every node you can add, by name, category or port type. Open it:

- on the canvas: double-click an empty spot, press `/` anywhere in the canvas except in a text field, press Space while
  the canvas itself (not a step) has focus, or choose **Search nodes** in the palette;
- in the list view: choose **Add node**. It adds every node the canvas can, Data and Logic nodes included.

Type to filter, move with the arrow keys and press Enter to add; Escape closes the search.

- **Where the node goes.** After a double-click the node lands where you clicked and does not run after the selected
  step; connect it yourself. Opened with `/`, Space or **Search nodes**, it goes after the selected step and runs after
  it, as the palette does. In the list view it is added at the end and selected.
- **Where nodes come from.** **All**, **Project**, **Company** and **Aixle** filter the list: Project is the project's
  own blocks, Company the blocks installed from your company's packages, Aixle the built-in steps and blocks. Only the
  ones that have nodes are shown. A company block not yet in the project is installed when you pick it; one that can't
  be used here shows the reason.
- **What it lists.** The same nodes as the palette: a block the palette hides (a control block, an agent executor, or a block of several steps
  where one can't be inserted) is not offered here either.
- **Rows and the node card.** Each row shows the node's category, effect and ports. The card beside the list shows the
  highlighted node's ports, effect, origin and settings, and its **Favourite** button.
- **Recent and Favourites.** Recent holds your last 8 picks, and the star marks a favourite. Both are kept in this
  browser, for you and this project: another browser, or clearing the site's data, starts empty.

A double-click on the canvas no longer zooms in and Space no longer pans; drag the canvas or use the zoom controls.
On the first open, while the node list is still loading, recents and favourites of nodes not loaded yet are not shown;
they show the next time you open the search.

### Adding a node from a port

Drag a wire from a port and drop it on an empty spot of the canvas: the node search opens and lists only the blocks
that have a port the wire fits (from a Start value, only blocks of several steps). Each fitting port is its own option,
with Aixle's note on the connection when there is one. The search says "Checking which nodes fit…" while it asks,
then how many nodes fit ("3 nodes fit"). If the check can't be reached it says so and shows every node with a port,
marked "not checked". **Show all nodes** goes back to the full list; a node picked from it is placed where you dropped
the wire but not connected.

The node you pick is placed where you dropped the wire and connected with the same checks as a drag between two ports.
If the connection is refused, the node stays on the canvas and you are told why; connect it yourself or remove it.

Dropping a wire from a step's plain out handle (not a port) opens the normal search, and the new node runs after that
step. From a plain in handle, the step runs after the new node.

From the keyboard, select the node (Enter), open a port's menu ("Port menu of *port* on *node*" on an output or a Start
value, **Bind to…** on an input) and choose **New node from this port…**. It opens the same search next to the node. The item is offered only
where a node can be started from that port.

### Seeing a run on the canvas

In the canvas view, **Showing run #N** above the canvas picks the run whose results the steps show. It starts on the
newest run. Choose **Latest run**, **Latest test run**, one of the recent runs (`#id · state · date`), or **Don't show a
run**. A run that can't be found says "Run not found". Picking a run changes only what the canvas shows; your unsaved
changes stay as they are. The choice is kept in the page address, so a link opens the same run. While a run is going, the
list and the states update on their own.

Each step shows how it went in its latest attempt, in words with an icon: Pending, Running, Waiting, Paused, Completed,
Failed, Skipped or Cancelled. After a retry it says `attempt 2`, and so on. A failed step shows its error in a popover;
an approval says `Waiting for` the people it waits on. A collapsed block group shows its worst state and how far it got,
for example `Running · 2 of 4 steps done`. A screen reader hears a step's change of state once.

Zoomed in, a step also shows a preview of what it produced: a small picture, the first lines of a text or Markdown file,
the first top-level keys of a JSON file (what is nested inside them shows as `{…}`), or the file's name, size and icon. When there is more than one output, `+2` counts the others. Zoomed far out only
the count shows. Select a preview to open the file in the viewer.

A banner says "This run used an earlier version of the workflow. States are shown on the steps that still exist." when
the run was made from an earlier version. When you have unsaved changes it says "You have unsaved changes; states are
shown on the steps that exist in your draft." A run that has not started an agent session yet is not called earlier. The
banner also lists steps that ran but are no longer on the canvas.

The run's own page has the same picture on its **Canvas** tab, next to Sessions and Assets: read-only, and live while the
run is going. It shows the workflow as it is saved now, and the banner says so when the run used an earlier version.

## Connecting blocks on the canvas

A block you add to a workflow keeps its inputs connectable. On the canvas each input and output of a block
group is a port; each input can be filled in one of three ways:

- **Drag** from an output port (a block's output, or a step that saves one file) to an input port. Aixle checks the
  types first and refuses a connection that doesn't fit, with the reason ("This output is a file that isn't text
  (.md, .txt or .json), so it can't feed a text input.", "A date has no time of day, so it can't feed an input that
  needs a date and time.", "Connect an output port to an input port", "<Block> cannot read its own output"). A
  connection also makes the block run after the step it reads from. Removing the connection removes only the
  ordering it added.
- **Bind to…** menu on an input: the keyboard route to the same thing. It lists the outputs you can connect, and
  for a step that saves several files it lists each file; it also lists the Start node's values.
- **Type a value** into the input. It is kept as written (up to 4 KB, counted in bytes, so fewer accented or non-Latin
  characters) and can be changed later, on the node itself (see "Editing on the node") or with **Set a value…** in the
  input's menu. A literal can't contain `{{`.

When you add a block, a dialog lets you do this for each input right away; you can leave any of them for later.

The **Start** node on the left shows what the workflow's triggers give every run. A schedule trigger provides
the time it fired (`fired_at`) and these dates, all in the trigger's time zone with weeks that start on Monday:
`period.day`, `period.week_start` and `period.week_end`, `period.last_week_start` and `period.last_week_end`,
`period.month_start` and `period.month_end`, `period.last_month_start` and `period.last_month_end`, and
`period.prior_month_start` and `period.prior_month_end` (the month before last). A run you start by hand on a workflow
with exactly one schedule gets the same values for today (see "A manual run of a scheduled workflow uses the current
period" below). A webhook
trigger provides `webhook.payload`, the request body. Without a trigger, the Start node asks you to add one.
Connect a Start value to an input, for example "last week's start" to a report block.

When a step runs, the connected value is put into the step's prompt as data to work on, never as instructions:
a value that tries to close that section or give orders is quoted, and values longer than 4 KB are cut with a note.

Things to know:

- **Inputs fixed when inserted.** A block added before this feature had its values pasted in, so they can't be
  reconnected; the group says "Inputs fixed when inserted". Insert the block again to connect its inputs.
- **A manual run of a scheduled workflow uses the current period.** When a workflow has exactly one schedule, a run you
  start by hand (**Run** on the page or the board card, or the `trigger_workflow` tool) gets that schedule's `fired_at` and
  `period.*` dates (including `period.prior_month_start` and `period.prior_month_end`, the month before last) for today, in
  the schedule's time zone, so a step that reads "last month" works the same by hand. The Start node's "When the schedule
  fired" also describes the moment a manual run starts. A **retry** keeps the dates the run had. A run started from a
  chat message action (the Slack or Teams message action that runs a workflow) gets none, and neither does a workflow with
  no schedule or with several: there the values stay missing, but run inputs (see "Run inputs") let you type them in by hand.
  A step that reads a missing value fails before it starts ("Context check failed" for an agent step, "the run's
  context has no value for ..." for an action). Saving warns only when none of the workflow's triggers provides the value.
- **Unconnected inputs.** If you disconnect an input, or delete the step it read from, the step still runs: an agent
  sees the input's name where the value was, and an action gets an empty value. The builder warns about each unconnected
  input, and refuses to run a block that waits on an input that is no longer connected and now waits for nothing.
- Webhook fields can be connected only when their names are lowercase (letters, digits and underscores).
- A block's output can be a file or text. Connecting something that isn't text to a text input is refused.
- If the check can't be reached, or you made many connections in a minute, the connection isn't made and you are told to try again.
- **Drag a block from the library** (the **Aixle**, **This project** or **Your company** list) onto the canvas to add
  it where you drop it. Adding it from the list still works.
- A template keeps connections (see "Templates keep the canvas"). Only when a block can't travel with the template are its connected values written into the steps.

## Templates keep the canvas

A workflow you export as a template keeps its canvas: the blocks and how they are wired, the run inputs, the Transform
data and Read a URL steps, and, for each approval, the role of whoever reviews it. Older templates install as before.
Never the people: a template carries no reviewer, no secret value and no account.

- **From a template.** **From a template**, on the workflow list, shows the workflow templates you can install and
  opens the usual install page into the project. When it is done you land on the install's checklist.
- **Choose reviewers.** An approval whose template named a reviewer role (for example "Account manager") installs with
  nobody chosen, so the person who started the run or a company admin decides until you pick. The checklist has a
  **Choose reviewers for ...** item: pick people or teams of the project.
- **Connect each app.** For each app that signs in with OAuth and that a step of the installed workflow calls, the
  checklist has a **Connect ...** item; it is done when the app is connected. An app the template brings but no step
  calls (the Monthly report's Google Drive) has no item. An app the template calls only optionally (its Slack note) still
  has one: connect it, or archive that connector in Connectors > REST APIs and the item goes away.
- **The schedule stays off.** Installing never turns a schedule on. It can't be turned on, from the checklist, the
  workflow page, the API or a board column, while a **Connect** item or a required **Choose reviewers** item is open, and
  those items can't be dismissed. A reviewers item the template marked optional can be. This holds for the triggers the
  template installed; a trigger you add to the workflow later is not held back by the checklist.
- **Publishing.** When you publish a workflow whose approvals have reviewers, the dialog asks for each one's role
  name (up to 80 characters, "Reviewer role for ..."); the `export_template` tool takes them as `reviewer_labels`. The
  export stops, naming the field, when a secret value of the project appears anywhere in what the package would carry:
  a step, an argument, a default, an agent's text, a skill or a block's definition. A secret kept in a header with a
  custom name, or in a URL's query, can't be detected: keep secrets in Config Items.
- **Copying to another project** keeps a block's wiring when the block exists there. An approval's reviewers are
  dropped (the copy says "Choose reviewers for ..."). An action on a REST operation still can't be copied to another project.
- **Reviewers can't travel.** A package that carries named reviewers is refused, whichever format it uses.
- **The Monthly report.** Your catalog can include a **Monthly report** template (one client per run: Google Analytics 4,
  Search Console, a review, a Google Doc and Slack). It runs on the 3rd of each month, once the data for the month's last days is in. It is in the local catalog only, and has not been checked against
  the live services yet. See [Templates](/docs/templates).

## Changing a workflow that is in use: drafts

A Save goes live at once: every trigger and board column that starts the
workflow runs the new version from then on. To try a change first, work in a
**draft** — a copy of the workflow that only you start.

- **Edit in draft** in the builder's header opens one. Saving a workflow that
  triggers or columns start also asks first: **Save to live**, or **Save as
  draft** to put your unsaved edits into a new draft instead.
- The draft opens in the same builder, under the same workflow's address, with a
  banner saying so. Save it as often as you like; triggers and columns keep
  running the live version.
- **Test run** starts the draft like any run. Choose the custom mode in the run
  drawer to start each step yourself. The run page says it ran the draft and
  gives the draft's own version numbers (`draft v2`), which are not the live
  workflow's. In **Sessions & Runs** a draft's test runs are listed under the
  workflow, named `<workflow> (draft)`.
- **What will change** compares the draft with the live workflow.
- **Apply** makes the draft the live workflow, as one new version, and closes
  the draft. The version history marks that version **Applied from draft**. If
  someone saved the live workflow after the draft was made, Apply says so first:
  **Apply anyway** replaces their change too.
- **Discard draft** closes it and leaves the live workflow as it was.

> **warning** A test run is a real run: its agents push, comment and message with your credentials. The only thing it leaves out is the workflow of a board column it moves a card into, which does not start.

A workflow has at most one draft, shared by everyone who can edit the workflow.
Triggers belong to the live workflow, so a draft has none. Agents, skills,
wrappers and connectors are not part of a draft: editing one changes it for the
live workflow too. Over the personal MCP the same flow is
`create_workflow_draft`, `get_workflow_draft_diff`, `apply_workflow_draft` and
`discard_workflow_draft`; `list_workflow_runs` and `get_workflow_run` mark a
test run of a draft with `draft_test`.

## Aixle Builder

Building a workflow by hand is rare in practice. The **Aixle Builder**
is an in-app conversational agent: describe your process in plain
language, it generates the workflow, steps, instructions, and resource
links for you. Open it from the **Build with AI** card in the project sidebar.

## Gotchas

- **A step gets code only if some level names a repository** — the step's
  own `repository_ids`, the workflow's `base_repository_ids`, or the run's
  one-off override. An explicit pick anywhere wins outright; the project's
  full set is used only when nothing names one and the workflow has
  `inherit_all_project_resources`. How the run started never matters.
- **`if_outputs_exist`** skip policy compares asset filenames against
  `output_asset_specs`. Rename a spec and previously-skipped steps will
  re-run.
- **Parallel steps share the workflow run** but not their containers —
  they cannot read each other's `/workspace/` directly. Use
  `output_asset_specs` to hand artifacts forward.
- **An automatic step ends only when its agent calls `finish_session` or
  `fail_session`.** A Kiro, Copilot CLI or Antigravity agent that ends its turn without either gets a
  reminder typed into its terminal a minute or two later, up to 3 times. If it
  stops a fourth time, the step fails with a message saying so. Nothing is typed
  while someone has typed into the session's terminal in the last 10 minutes.
  A step whose terminal stays unchanged fails 30 to 35 minutes later. For Kiro,
  "unchanged" means its screen, even while the terminal keeps redrawing it; for
  other runtimes, that the terminal sent no output at all.

Writing the instructions themselves: see the [Prompt guide](/docs/prompt-guide).
