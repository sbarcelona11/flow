# Changing Temporal workflow code

> How to change code under `app/temporal/workflows/` without breaking executions
> that are already running, and how the test suite checks it.

## Why a change can break a running execution

A worker does not keep an execution's state in memory. When it picks an execution
up (after a deploy, a restart, or a cache eviction) it **replays** the execution's
history through the current workflow code and checks that the code issues the same
commands, in the same order, that the history records: schedule this activity,
start that timer, record this marker. If the code now does something else at any
point, the workflow task fails with a nondeterminism error (`[TMPRL1100]`). The
server retries that task forever, so the execution is stuck until code that
replays it is deployed.

Our executions stay open for a long time. Every workflow run starts as
`WorkflowExecutionWorkflowV2` and can stay open for 40 days
(`TemporalWorkflowRegistry::RUN_TIMEOUT`), long enough for a suspended step to
wait out its 30-day restore window. Every deploy therefore replays histories
recorded by older code.

`WorkflowExecutionWorkflowV2` inherits its step loop from
`WorkflowExecutionWorkflow`, and `ContainerWorkflowV2` inherits its phases from
`ContainerWorkflow`. A change to the parent changes the child too.

## What is safe and what is not

Safe without a patch, because it does not change which commands are issued:

- Changing an activity's implementation, including what it returns. Replay uses
  the results recorded in history, not new results.
- Adding or changing a signal handler that only writes instance variables.
- Removing code that no execution can reach.
- Changing log lines.
- The Condition node (P13b-1): it needs no workflow change. A condition is an
  ordinary action step, and the branch verdict reaches the workflow only through
  the existing skip check (`CheckSkipActivity`, which returns a different result
  for a step on a branch not taken). The step graph a run decides by is frozen in
  `workflow_runs.step_graph`, read by activities, never by workflow code.
- The Run a workflow node (P13b-2): `WorkflowExecutionWorkflowV2` gained a
  `run_children` branch without a patch. No execution started before it has a
  `run_workflow` step (the kind could not be saved), so none reaches the new code,
  the same reasoning as the approval, wait and action steps below. The diff against
  the previous version is additions only: `run_workflow` in `SESSIONLESS_KINDS`,
  two constants, one `when "run_workflow"` in `execute_step`, and new private
  methods (`run_children`, `child_future`, `await_children`, `start_children`,
  `child_closed`, `cancel_children`, `finish_children`, `remaining_run_time`) plus
  the class method `child_execution_timeout`. The node starts a **child workflow**
  (`start_child_workflow`) of the same class, with id
  `workflow-execution-<run id>` (deterministic, so a replay or a reset of the
  parent addresses the same child), `parent_close_policy` REQUEST_CANCEL and id
  reuse policy REJECT_DUPLICATE. The four activities it calls
  (`workflow_start_children_activity`, `workflow_child_closed_activity`,
  `workflow_cancel_children_activity`, `workflow_finish_children_activity`) are
  registered in `app/temporal/workflows.yml` and take and return ids and small
  words only, so no input, output or message of the child is recorded in the
  parent's history. The child's result is never read in workflow code: what the
  child did is read from the database by `child_closed`.
- The For each item node (P13b-3): the same `run_children` branch starts one child
  per item in a bounded window, with **no patch**. It only adds code to the
  `run_children` branch and its helpers (`child_future` now takes the Temporal
  cancel handle and a started flag; `await_children` and `cancel_children` are
  called as described here). Every history recorded before it replays unchanged,
  because a single Run a workflow step is a one-item loop with the same command
  order (start, `child_closed`, finish) and an execution started earlier has no
  `for_each` step (the key could not be saved). The window starts only the items
  the start activity marked `to_start`, never one while a closed child is unread,
  calls `child_closed` once per started child and never after a stop or a cancel,
  and on a stop calls `cancel_children` once (not at all when nothing is running)
  and cancels through the Temporal handle only the children whose start was not yet
  confirmed. A patch `run-children-cancel-handles` was added while building this
  and **removed again**: a child that was started gets its cancel through its row
  and the signal, so the recorded `run_workflow_parent_cancelled` history replays
  without it. No patch is used for the loop, and `UpdateWorkflowRunStatusActivity`
  is untouched (its `:running` report stamps the item's body fingerprint). The
  guard against a stopped run (`Workflows::RunGuard`) lives in activities only, so
  it changes no history. Nothing from an item (value, key, output) is passed to
  Temporal: activities take ids and return small words.

Needs a patch, because a recorded history would see different commands:

- Adding, removing or reordering activity calls, timers (`Workflow.sleep`,
  `Workflow.timeout`), child workflows or markers.
- Changing a condition that decides whether one of those runs, including how a
  signal or an activity result is interpreted.
- Renaming an activity in `app/temporal/workflows.yml`. The activity type is
  part of the command.
- Changing the activity or timer id sequence, for example by starting activities
  in a different order.

## Using `patched`

Put the new behaviour behind `Temporalio::Workflow.patched("<patch-id>")`:

```ruby
if Temporalio::Workflow.patched("step-state-decides-without-signal")
  # new behaviour
else
  # old behaviour, exactly as it was
end
```

A new execution records a marker the first time it reaches the call, and gets
`true`. Replaying a history that has the marker also gets `true`. Replaying a
history recorded before the patch gets `false` and keeps the old behaviour for the
rest of that execution.

Rules:

- Call `patched` at the point where the old and new code diverge, not earlier.
  Calling it at the start of `run` would put a marker into every history,
  including histories that never reach the change.
- Patch ids are permanent. Never reuse one for a different change.
- Do not call `patched` in `initialize`. The SDK does not allow commands there.
- Retire a patch in two deploys:
  1. Once no execution started without the patch can still be open, replace
     `patched(id)` with `Temporalio::Workflow.deprecate_patch(id)` and delete
     the old branch. That is 40 days after the deploy (`RUN_TIMEOUT`), plus a
     margin.
  2. Once no execution started before step 1 can still be open, delete the
     `deprecate_patch` call.

  Deleting a `patched` call in one step breaks every history that has its
  marker (`Non-deprecated patch marker encountered`).

Patches in use:

| Patch id | Workflow | What it guards |
|---|---|---|
| `keep-signals-delivered-before-run` | `WorkflowExecutionWorkflow` (and V2) | `run` no longer clears decisions that signals delivered before it |
| `keep-signals-delivered-during-launch` | `WorkflowExecutionWorkflow` | a retried step's decision is cleared before its launch, so a signal that arrives while the launch activity runs is kept |
| `step-state-decides-without-signal` | `WorkflowExecutionWorkflowV2` | a Skip or Approve that is written to the step counts even if its signal is lost |
| `mark-policy-skipped-step-runs` | `WorkflowExecutionWorkflow` (and V2) | a step its skip policy skips gets its step run marked `skipped`, with the reason, instead of left `pending` |
| `team-quota-retry` | `WorkflowExecutionWorkflow` (and V2) | a step of a team's run that stopped on its owner's quota and is set to retry is handed to the team's next member (`workflow_reassign_run_owner_activity`) and retried, instead of failing the run |
| `team-handoff` | `WorkflowExecutionWorkflow` (and V2) | a step of a team's run that stopped on its owner's quota or login is handed to the team's next member and run again whatever its `on_failure`, without spending a retry; supersedes `team-quota-retry` for new executions |
| `review-revise` | `WorkflowExecutionWorkflowV2` | a reviewer's "request another version" on an approval: the agent step it reviews runs again on a new attempt (`workflow_start_revision_activity`), then a new review opens. Called where a revise is first seen (the `step_revised` signal, a polled `"decision" => "revised"`, an expiry that reports `"revised"`), so the marker is recorded only by executions that reach one. A revise that reaches an execution recorded without the marker is ignored, as that code ignored it. Deploy note: roll the workers out no later than web for this release. If web serves a revise first, an old worker ignores it, and the new worker then replays the signal without the marker, so the approval stays locked (approve, reject, edit and skip are refused) and the run fails at the timeout |

## The replay test

`test/temporal/workflows/history_replay_test.rb` replays every history under
`test/fixtures/files/temporal_histories/<workflow>/<scenario>/<label>.json`
through the production workflow classes, with the activity names the registry
gives them. It fails on any nondeterminism error and names the history. A second
test fails if a scenario in `test/support/temporal_history_scenarios.rb` has no
recorded history.

A scenario is one execution: its input, scripted activity results, and a `drive`
that sends signals or a cancel once the execution is waiting on a timer. The
recorder runs it against the time-skipping test server and saves the history.

The label says which code recorded the history:

- `2026-09-23-develop-1a9fb535`: `develop` at 1a9fb535, before the patches
  above existed.
- `2026-09-23`: the code with those patches.
- `2026-10-30`: the code with `mark-policy-skipped-step-runs`, recorded for the
  scenarios it changes.
- `2026-11-11-before-team-quota-retry` and `2026-11-11`: the
  `quota_failure_retried_by_policy` scenario before and after `team-quota-retry`.
- `2026-11-13-before-team-handoff` and `2026-11-13`: the
  `quota_failure_handed_to_team_member` and `login_failure_handed_to_team_member`
  scenarios before and after `team-handoff`, and `quota_failure_retried_by_policy`
  after it.
- `2026-11-16`: the approval and wait steps of `WorkflowExecutionWorkflowV2`
  (`approval_approved`, `approval_expired`, `delayed_wait`,
  `agent_and_approval_in_one_batch`). No patch guards them: no execution started
  before them has an approval or wait step, so none reaches their code.
- `2026-11-17`: the action steps of `WorkflowExecutionWorkflowV2`
  (`mcp_action_completed`, `wrapper_action_completed`, `action_outcome_unknown`).
  No patch guards them, for the same reason: no execution started before them
  has an action step.
- `2026-11-25`: `approval_revised_then_approved` of `WorkflowExecutionWorkflowV2`,
  a revise answered by a new version of the agent step and then an approval, with
  the `review-revise` marker.
- `2026-12-01`: the Run a workflow node (six scenarios, each recorded for the
  new code only: `run_workflow_child_completed`, `run_workflow_child_failed`,
  `run_workflow_child_approval` (the child waits on an approval),
  `run_workflow_parent_cancelled` (a cancel through `WorkflowService.cancel`: the
  signal, `cancel_children` and `finish_children` run), `run_workflow_refused_before_start`
  and `run_workflow_child_cancel_request`). In the last one, a Temporal cancel of
  the parent raises `CanceledError` in `wait_condition`: the parent execution ends
  cancelled, `cancel_children` and `finish_children` are not called, Temporal
  delivers the cancel to the child, and neither side writes a "cancelled" status.
  The database is healed by `Workflows::ChildRunReconciler`, not by workflow code.
  Production cancels go through `WorkflowService.cancel` plus the signal.
  Replay checks command types, not their attributes, so the policy, id reuse and
  timeout of the child are pinned by `workflow_execution_workflow_v2_children_test`
  (it reads them from the recorded start-child events) and not by replay. No
  patch guards the node.
- `2026-12-01`, For each: the item scenarios (`for_each_three_items_two_parallel`,
  `for_each_one_failed_continue`, `for_each_fail_fast_cancels_running`,
  `for_each_parent_cancelled` (both started children get the row and the signal,
  and no cancel request), `for_each_retry_failed_items`, `for_each_empty_list` and
  `for_each_budget_stop`), recorded for the new code only; no existing history was
  touched. `TemporalHistoryScenarios.for_each_scenario` builds an unrecorded
  variant. The window, `closed` after a stop, the 100-item size (under 2,000
  events) and the absence of item values in any history are pinned by
  `workflow_execution_workflow_v2_children_test`. The grace wait for a child that
  never closes (`await_children` timing out) cannot be built in-process and is
  untested.

### When you change workflow code

1. Make sure the histories on disk come from the code you are about to change.
   If you add a scenario for the path you are changing, record it **before**
   the change, with the current code:

   ```bash
   docker compose exec -T web env RECORD_TEMPORAL_HISTORIES=$(date +%F)-before-<change> \
     TEMPORAL_HISTORY_SCENARIOS=workflow_execution_workflow/<scenario> \
     bin/rails test test/temporal/workflows/history_replay_test.rb
   ```

2. Make the change, behind `patched` where the list above says so.
3. Run the replay test. If it fails, the change is not replay-safe.
4. Record histories for the new code under a new label:
   `RECORD_TEMPORAL_HISTORIES=$(date +%F)`. Leave `TEMPORAL_HISTORY_SCENARIOS`
   unset to record every scenario. Recording never overwrites a history with a
   different label.
5. Commit the new histories and keep the old ones.

Delete a history only when no execution shaped like it can still be open, which
is when you retire the patch it covers. A history for a workflow that did not
change is a duplicate of the one before it and does not need to be recorded again.

A history can stay after its scenario has been removed. It is a record of what
older code did, and the replay test still replays it.

## Workflow task failures are reported

An exception from workflow code that is not a Temporal failure (a `NoMethodError`,
or an illegal call that the SDK turns into `NondeterminismError`) fails the
workflow task. It does not fail the workflow. The SDK only logs it at WARN, so
`Interceptors::SentryInterceptor` reports it to Sentry, tagged
`temporal.failure=workflow_task` with the workflow type, id and run id. A task
that fails again on retry is reported at most once an hour per run and error.

The interceptor does not see a nondeterminism error detected by the SDK core
(commands that do not match the history). That error shows up only as a
`WorkflowTaskFailed` event in the Temporal UI. The replay test is what prevents it.
