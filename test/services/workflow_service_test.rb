# frozen_string_literal: true

require "test_helper"

class WorkflowServiceTest < ActiveSupport::TestCase
  include PackageUpgradeHelper

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    @workflow = create(:workflow, scope: @project)
    @step1 = create(:step, workflow: @workflow, position: 1, name: "Step 1")
    @step2 = create(:step, workflow: @workflow, position: 2, name: "Step 2")
    @credential = create(:agent_credential, user: @user, company: @company)
  end

  # == budget cap ==

  test "enqueue copies the workflow's cap to the run, and a retried run gets the current one" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    @workflow.update!(budget_cents: 300)
    first = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
    @workflow.update!(budget_cents: 800)
    retried = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web, retried_from: first)

    assert_equal [ 300, 800 ], [ first.reload.budget_cents, retried.reload.budget_cents ]
  end

  test "enqueue leaves the run uncapped when the workflow has no cap" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    assert_nil WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web).reload.budget_cents
  end

  # == start ==

  test "start refuses a run whose owner has no agent credential in this company" do
    @credential.destroy!
    create(:agent_credential, user: @user, company: create(:company_membership, user: @user).company)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_equal [ "No agent credentials. Connect an agent in Profile settings to run workflows." ],
                 run.errors.full_messages
    assert_equal 0, WorkflowRun.count
  end

  test "start creates workflow run with step runs and starts temporal" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web
    )

    assert run.persisted?
    assert_equal @workflow.id, run.workflow_id
    assert_equal @project.id, run.project_id
    assert_equal @user.id, run.user_id
    assert_equal "web", run.source
    assert_equal 2, run.step_runs.count
  end

  test "a run's step runs are created pending, in step order, at a cost that does not grow with the steps" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    @step2.update!(position: 0)
    queries = lambda do
      count = 0
      counter = lambda do |*, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        count += 1 if payload[:sql].match?(/step_runs/)
      end
      run = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
      end
      [ run, count ]
    end

    run, two_steps = queries.call

    assert_equal [ @step2, @step1 ], run.step_runs.order(:id).map(&:step)
    assert_equal %w[pending pending], run.step_runs.map(&:state)
    assert_equal 2, run.step_runs_count
    assert_equal 2, run.reload.step_runs_count

    (3..5).each { |position| create(:step, workflow: @workflow, position: position) }
    assert_equal two_steps, queries.call.last
  end

  test "start persists agent_runtime when provided" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web,
      agent_runtime: "claude_code"
    )

    assert run.persisted?
    assert_equal "claude_code", run.agent_runtime
  end

  test "start with task associates board_task" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web,
      task: task
    )

    assert run.persisted?
    assert_equal task.id, run.board_task_id
  end

  test "start validates non_interactive mode against step compatibility" do
    @step1.update!(allow_non_interactive: false)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web,
      mode: :non_interactive
    )

    assert run.errors[:mode].any?
    assert_not run.persisted?
  end

  test "start runs a workflow with an approval step non-interactively" do
    @step1.update!(allow_non_interactive: true)
    @step2.destroy!
    create(:step, workflow: @workflow, position: 3, kind: "approval")
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: :non_interactive)

    assert run.persisted?, run.errors.full_messages.to_sentence
  end

  test "a non-interactive run is allowed with an action step" do
    @step1.update!(allow_non_interactive: true)
    @step2.destroy!
    with_feature(:workflow_action_steps, true, company: @project.company) do
      create(:step, workflow: @workflow, position: 3, kind: "action", agent: nil,
                    kind_config: { "target" => "wrapper", "tool_id" => create(:tool, scope: @project).id, "effect" => "write" })
      TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

      run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: :non_interactive)

      assert run.persisted?, run.errors.full_messages.to_sentence
    end
  end

  test "start ignores a control step that predates its non-interactive default" do
    @step1.update!(allow_non_interactive: true)
    @step2.destroy!
    approval = create(:step, workflow: @workflow, position: 3, kind: "approval")
    approval.update_column(:allow_non_interactive, false)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: :non_interactive,
                                overrides: { approval.id.to_s => { "auto_run" => true } })

    assert run.persisted?, run.errors.full_messages.to_sentence
  end

  test "start refuses an override that runs a step requiring input automatically, in any mode" do
    @step2.update!(allow_non_interactive: true)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    runs = %i[mixed non_interactive].map do |mode|
      WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: mode,
                            overrides: { @step1.id.to_s => { "auto_run" => true } })
    end

    runs.each do |run|
      assert_not run.persisted?
      assert_equal [ "Cannot run automatically: steps Step 1 require user interaction" ], run.errors.full_messages
    end
  end

  test "start lets an override hold a step that may run automatically for input" do
    @step1.update!(allow_non_interactive: true)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: :mixed,
                                overrides: { @step1.id.to_s => { "auto_run" => false }, @step2.id.to_s => { "auto_run" => false } })

    assert run.persisted?
  end

  test "start refuses a run that would fail on a reference, and names it" do
    asset = create(:asset, scope: @project, created_by: @user, name: "brief.md")
    @step2.update!(instructions: "Read {{asset:#{asset.id}}}.")

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_match(/This workflow would fail: "Step 2" references brief\.md, which is not attached to it\./,
                 run.errors.full_messages.to_sentence)
  end

  test "start counts the files picked for the run when a first step needs one" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    @step1.update!(input_asset_specs: [ { "name" => "brief.md" } ])
    brief = create(:asset, scope: @project, created_by: @user, name: "brief.md")

    refused = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    started = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, input_asset_ids: [ brief.id ])

    assert_not refused.persisted?
    assert_includes refused.errors.full_messages.to_sentence, "requires brief.md"
    assert started.persisted?
  end

  test "a data-flow check that crashes does not stop a run" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    DataFlow::Check.stubs(:for_workflow).raises(StandardError, "boom")

    assert WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web).persisted?
  end

  test "start refuses a run with a step on a block its publisher revoked, and names the reason" do
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    version = record_version(px(1))
    install_px(version, project: @project, session: UserSession.start!(user: @user))
    operation = ApiOperation.find_by!(name: "list_items")
    @step2.update!(kind: "action", kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id,
                                                  "effect" => "read", "block" => "acme/list-items@1" })
    version.revoke!(kind: "revoked", reason: "leaks data", by: @user)
    Packages::RevocationSweepJob.perform_now([ version.id ])

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_equal %(This workflow can't run: "Step 2": its connector Px API was revoked by its publisher: leaks data),
                 run.errors.full_messages.to_sentence
  end

  test "start refuses a run on a revoked version even before the sweep ran" do
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    version = record_version(px(1))
    install_px(version, project: @project, session: UserSession.start!(user: @user))
    operation = ApiOperation.find_by!(name: "list_items")
    @step2.update!(kind: "action", kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read" })
    version.revoke!(kind: "revoked", reason: "leaks data", by: @user)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_equal %(This workflow can't run: "Step 2": its connector Px API was revoked by its publisher: leaks data),
                 run.errors.full_messages.to_sentence
  end

  test "a revocation check that crashes refuses the run" do
    Packages::RevocationCheck.stubs(:errors).raises(StandardError, "boom")

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_equal "This workflow can't run: checking whether a package it uses was revoked failed. Try again.",
                 run.errors.full_messages.to_sentence
    assert_equal 0, WorkflowRun.where(workflow: @workflow).count
  end

  # == cancel ==

  test "cancel sends signal and cancels active step runs" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "workflow_cancelled", nil).once

    WorkflowService.cancel(run: run)

    run.reload
    assert_equal "cancelled", run.state
  end

  # The cancellation itself is not the news — the reason is. A session killed by a
  # spend limit or a lost node has one, and the step is where a user sees it.
  test "cancel carries the session's diagnosed reason onto the step run" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    session = create(:terminal_session, user: @user, project: @project,
                                        error_message: "You've hit your individual spend limit")
    step_run.update!(terminal_session: session, state: "running")
    Sessions::Lifecycle.stubs(:cancel)

    WorkflowService.cancel(run: run)

    assert_equal "You've hit your individual spend limit", step_run.reload.error_message
  end

  test "cancel leaves the step run unexplained when the generic reason is all there is" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    session = create(:terminal_session, user: @user, project: @project, error_message: "Workflow cancelled")
    step_run.update!(terminal_session: session, state: "running")
    Sessions::Lifecycle.stubs(:cancel)

    WorkflowService.cancel(run: run)

    assert_predicate step_run.reload.error_message.to_s, :empty?
  end

  test "cancel records a workflow_cancelled activity on the task's board" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal)
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, task: task)

    assert_difference("BoardActivity.count", 1) do
      WorkflowService.cancel(run: run)
    end

    activity = BoardActivity.by_event_type(:workflow_cancelled).sole
    assert_equal task.id, activity.board_task_id
    assert_equal run.id, activity.metadata["workflow_run_id"]
  end

  # A run fails when its Temporal execution crashes before the in-flight step
  # could mark itself. Without the fan-out the step stays "running" behind a
  # failed run, which get_workflow_run then shows as a live step on a dead run.
  test "fail marks the run's still-active step runs failed" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    step_run.update!(state: "running")

    WorkflowService.fail(run: run)

    assert_equal "failed", run.reload.state
    assert_equal "failed", step_run.reload.state
    assert_equal "Run failed while this step was in flight", step_run.error_message
  end

  test "fail carries the session's diagnosed reason onto the orphaned step run" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    session = create(:terminal_session, :failed, user: @user, project: @project,
                                        error_message: "Session terminated: no output for 30 minutes.")
    step_run.update!(terminal_session: session, state: "running")

    WorkflowService.fail(run: run)

    assert_equal "failed", step_run.reload.state
    assert_equal "Session terminated: no output for 30 minutes.", step_run.error_message
  end

  test "fail leaves an already-completed step run untouched" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    step_run.mark_completed!

    WorkflowService.fail(run: run)

    assert_equal "completed", step_run.reload.state
  end

  # == dispatch (transactional outbox) ==

  test "start marks the run dispatched once Temporal confirms the execution" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_equal "dispatched", run.reload.relay_state
    assert_equal 1, run.relay_attempts
    assert_nil run.relay_error
  end

  # The failure this whole mechanism exists for: TemporalService.start_workflow
  # answers a failed RPC with { ok: false }, not an exception, so the old code
  # discarded it and reported a run that would never execute as started.
  # The run is committed and the relay WILL start it, so the caller is not told
  # it failed; the outage is reported instead of raised at them.
  test "start reports a refused start and leaves the run enrolled in the outbox" do
    TemporalService.stubs(:enabled?).returns(true)
    TemporalWorkflowRegistry.expects(:start_workflow_execution)
      .once.returns(ok: false, error: "storage is (re)initializing")
    Sentry.expects(:capture_exception).with { |e| e.is_a?(WorkflowService::DispatchFailed) && e.message.include?("storage is") }

    returned = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    run = WorkflowRun.sole
    assert_equal run, returned
    assert_equal "pending", run.relay_state
    assert_equal "pending", run.state
    assert_equal 1, run.relay_attempts
    assert_match(/storage is/, run.relay_error)
  end

  # A run that was never handed to Temporal is worth nothing without its steps
  # being re-drivable too, so the row has to survive the failed start.
  test "a run stranded by a failed dispatch keeps its step runs and becomes relay work" do
    TemporalService.stubs(:enabled?).returns(true)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: false, error: "unavailable")
    Sentry.stubs(:capture_exception)

    WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    run = WorkflowRun.sole
    assert_equal 2, run.step_runs.count
    assert_empty WorkflowRun.stuck_for_relay
    travel_to(WorkflowRun::RELAY_GRACE.from_now + 1.second) do
      assert_equal [ run.id ], WorkflowRun.stuck_for_relay.pluck(:id)
    end
  end

  # Development and test run with Temporal switched off. Nothing is stranded there
  # — there is no executor to strand it from, and no relay either, since the relay
  # is itself a Temporal schedule.
  test "dispatch! does not raise when the deployment has Temporal switched off" do
    TemporalService.stubs(:enabled?).returns(false)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: false, error: "Temporal is disabled")

    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, relay_state: "pending")

    assert_nothing_raised { WorkflowService.dispatch!(run) }
    assert_equal "pending", run.reload.relay_state
  end

  test "dispatch! is safe to repeat and settles a run Temporal already had" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, relay_state: "pending")
    # A rejected duplicate is reported as success: the execution this run needs exists.
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true, workflow_id: "workflow-execution-#{run.id}")

    WorkflowService.dispatch!(run)

    assert_equal "dispatched", run.reload.relay_state
  end

  # == resolve_approval ==

  test "approving an approval step records who approved and signals the run" do
    run, approval_run = parked_approval
    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_completed", approval_run.id).once

    result = WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :approve, note: "Looks right")

    assert result[:ok]
    assert_equal "completed", approval_run.reload.state
    assert_equal "Approved by #{@user.name}: Looks right", approval_run.step_note
  end

  test "approving without a note records only who approved" do
    _run, approval_run = parked_approval
    TemporalService.stubs(:send_signal)

    WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :approve)

    assert_equal "Approved by #{@user.name}", approval_run.reload.step_note
  end

  test "an approver without a name is recorded by email" do
    _run, approval_run = parked_approval
    @user.update_column(:name, "")
    TemporalService.stubs(:send_signal)

    WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :approve)

    assert_equal "Approved by #{@user.email}", approval_run.reload.step_note
  end

  test "rejecting an approval step fails it with approval_rejected and signals the run" do
    run, approval_run = parked_approval
    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_rejected", approval_run.id).once

    WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :reject, note: "Wrong client")

    approval_run.reload
    assert_equal "failed", approval_run.state
    assert_equal "approval_rejected", approval_run.error_category
    assert_equal "Rejected by #{@user.name}: Wrong client", approval_run.error_message
  end

  test "a second decision on a resolved approval changes nothing" do
    _run, approval_run = parked_approval
    TemporalService.expects(:send_signal).once
    WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :reject)

    result = WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :approve)

    assert_equal({ ok: false, error: "This approval was already resolved." }, result)
    assert_equal "failed", approval_run.reload.state
  end

  test "an approval that already timed out cannot be approved" do
    _run, approval_run = parked_approval
    approval_run.mark_failed!("Approval timed out", error_category: :approval_timeout)
    TemporalService.expects(:send_signal).never

    result = WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: :approve)

    assert_equal({ ok: false, error: "This approval was already resolved." }, result)
    assert_equal "approval_timeout", approval_run.reload.error_category
  end

  # == resolve_approval: revise ==

  def revisable_approval(max_revisions: 2, base: 50)
    producer = create(:step, workflow: @workflow, position: base, name: "Draft")
    approval = create(:step, workflow: @workflow, position: base + 1, kind: "approval", agent: nil,
                             depends_on_step_ids: [ producer.id ], kind_config: { "max_revisions" => max_revisions })
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    create(:step_run, workflow_run: run, step: producer, state: "completed")
    [ run, create(:step_run, workflow_run: run, step: approval, state: "waiting_input") ]
  end

  def revise(approval_run, instruction, user: @user)
    WorkflowService.resolve_approval(step_run: approval_run, user: user, decision: :revise, instruction: instruction)
  end

  test "revising records the instruction, keeps the approval open for the workflow and signals step_revised" do
    run, approval_run = revisable_approval
    approval_run.update!(step_note: "Edited #{@user.name}: draft.md")
    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_revised", approval_run.id).once

    result = revise(approval_run, "  Shorter, mention overtime  ")

    assert_equal({ ok: true }, result)
    approval_run.reload
    assert_equal [ "waiting_input", "revised", "Shorter, mention overtime" ],
                 [ approval_run.state, approval_run.decision, approval_run.revision_instruction ]
    assert_equal "Edited #{@user.name}: draft.md\nRevision requested by #{@user.name}: Shorter, mention overtime",
                 approval_run.step_note
  end

  test "an instruction of exactly 2,000 characters is accepted" do
    _run, approval_run = revisable_approval
    TemporalService.stubs(:send_signal)

    assert revise(approval_run, "a" * 2_000)[:ok]
  end

  test "a revise without an instruction or with one over 2,000 characters is refused" do
    _run, approval_run = revisable_approval
    TemporalService.expects(:send_signal).never

    assert_match(/instruction/i, revise(approval_run, "  ")[:error])
    assert_match(/2,000/, revise(approval_run, "a" * 2_001)[:error])
    assert_nil approval_run.reload.decision
  end

  test "a revise is refused once the approval step has used up its revisions" do
    run, approval_run = revisable_approval(max_revisions: 1)
    create(:step_run, workflow_run: run, step: approval_run.step, state: "completed", decision: "revised",
                      revision_instruction: "Earlier")
    TemporalService.expects(:send_signal).never

    result = revise(approval_run, "Again")

    assert_match(/no more versions/i, result[:error])
    assert_nil approval_run.reload.decision
  end

  test "revisions of the same step in another run do not count" do
    other_run, = revisable_approval(max_revisions: 1)
    _run, approval_run = revisable_approval(max_revisions: 1, base: 60)
    create(:step_run, workflow_run: other_run, step: approval_run.step, state: "completed", decision: "revised")
    TemporalService.stubs(:send_signal)

    assert revise(approval_run, "Shorter")[:ok]
  end

  test "a revise is refused when the approval is not waiting, already decided, or allows no revisions" do
    TemporalService.stubs(:send_signal)
    _run, decided = revisable_approval
    decided.mark_completed!
    assert_equal "This approval was already resolved.", revise(decided, "Shorter")[:error]

    _run, pending_revise = revisable_approval(base: 60)
    assert revise(pending_revise, "Shorter")[:ok]
    assert_equal "This approval was already resolved.", revise(pending_revise, "Again")[:error]

    _run, plain = parked_approval
    assert_match(/does not allow requesting another version/, revise(plain, "Shorter")[:error])
  end

  test "approving, rejecting or editing an approval a reviewer asked to revise is refused" do
    TemporalService.stubs(:send_signal)
    _run, approval_run = revisable_approval
    revise(approval_run, "Shorter")

    %i[approve reject].each do |decision|
      result = WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: decision)
      assert_equal "This approval was already resolved.", result[:error], decision.to_s
    end
    assert_equal [ "waiting_input", "revised" ], [ approval_run.reload.state, approval_run.decision ]

    _run, _producer_run, edit_run, asset = editable_approval(base: 70)
    edit_run.update!(decision: "revised")
    assert_equal "This approval was already resolved.", edit_output(edit_run, asset, "late")[:error]
  end

  test "skipping an approval a reviewer asked to revise is refused" do
    TemporalService.stubs(:send_signal)
    _run, approval_run = revisable_approval
    revise(approval_run, "Shorter")
    TemporalService.expects(:send_signal).with(anything, "step_skipped", anything).never

    result = WorkflowService.skip_step(step_run: approval_run, user: @user, reason: "late")

    assert_equal({ ok: false, error: "This approval was already resolved." }, result)
    assert_equal [ "waiting_input", "revised" ], [ approval_run.reload.state, approval_run.decision ]
  end

  test "someone who may not control the run cannot ask for another version" do
    _run, approval_run = revisable_approval
    stranger = create(:user, company: @company)
    TemporalService.expects(:send_signal).never

    assert_match(/not allowed/, revise(approval_run, "Shorter", user: stranger)[:error])
    assert_nil approval_run.reload.decision
  end

  test "cancelling a run parked on an approval cancels the approval step" do
    run, approval_run = parked_approval
    TemporalService.stubs(:send_signal)

    WorkflowService.cancel(run: run)

    assert_equal "cancelled", approval_run.reload.state
  end

  # == approve_step ==

  test "approve_step marks completed and sends signal" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "running")

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_completed", step_run.id).once

    WorkflowService.approve_step(step_run: step_run)

    step_run.reload
    assert_equal "completed", step_run.state
  end

  # == budget failure reason ==

  test "complete clears a budget_exceeded reason, so a run that skipped past the refusal does not read as failed" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    refused = create(:step_run, workflow_run: run, step: @step1)
    refused.mark_failed!("Budget exceeded: this run has spent $1.00 of its $1.00 cap, so it was not started again.",
                         error_category: :budget_exceeded)
    run.mark_budget_failed!

    WorkflowService.complete(run: run)

    run.reload
    assert_equal "completed", run.state
    assert_nil run.failure_reason
    assert_equal "budget_exceeded", refused.reload.error_category
  end

  test "complete leaves another failure reason alone" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    run.update_columns(failure_reason: "stale_run")

    WorkflowService.complete(run: run)

    assert_equal "stale_run", run.reload.failure_reason
  end

  test "fail and cancel keep a budget_exceeded reason" do
    failed = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    cancelled = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    [ failed, cancelled ].each(&:mark_budget_failed!)
    TemporalService.stubs(:send_signal).returns(ok: true)

    WorkflowService.fail(run: failed)
    WorkflowService.cancel(run: cancelled)

    assert_equal [ "failed", "budget_exceeded" ], [ failed.reload.state, failed.failure_reason ]
    assert_equal [ "cancelled", "budget_exceeded" ], [ cancelled.reload.state, cancelled.failure_reason ]
  end

  test "retrying in place after the cap was raised starts the attempt that the cap refused" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    first = create(:step_run, workflow_run: run, step: @step1)
    first.update_columns(budget_cents: 100)
    session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                        state: "finished", started_at: 1.hour.ago)
    UsageStatistic.create!(terminal_session: session, cost_cents: 102)
    first.update_columns(terminal_session_id: session.id, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(true)
    TemporalService.stubs(:send_signal).returns(ok: true)
    ::Trackers::IssueFileCopy.stubs(:new).returns(stub(await: nil))

    refused = StepRun.next_attempt!(workflow_run: run, step: @step1)
    refused.update_columns(budget_cents: 100)
    assert Activities::Workflow::PrepareStepActivity.new.execute("step_run_id" => refused.id)["failed"]

    @step1.update!(budget_cents: 150)
    assert WorkflowService.retry_step(step_run: refused, confirm_resend: true)[:ok]
    retry_run = run.step_runs.where(step: @step1).order(:id).last
    assert_equal 150, retry_run.budget_cents

    result = Activities::Workflow::PrepareStepActivity.new.execute("step_run_id" => retry_run.id)

    assert_not result["failed"]
    assert_equal "running", retry_run.reload.state
  end

  # == retry_step ==

  test "retry_step creates new step_run and sends signal when the workflow execution is still open" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed", error_message: "Some error")

    TemporalService.stubs(:workflow_open?).with("workflow-execution-#{run.id}").returns(true)
    TemporalService.expects(:send_signal).with(
      "workflow-execution-#{run.id}", "step_retried",
      has_entries("old_step_run_id" => step_run.id, "new_step_run_id" => anything)
    ).once.returns(ok: true)

    result = nil
    assert_difference("StepRun.count", 1) do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    assert result[:ok]

    new_step_run = run.step_runs.where(step: @step1).order(:created_at).last
    assert_equal "pending", new_step_run.state
    assert_not_equal step_run.id, new_step_run.id
  end

  test "retry_step starts a brand-new run reusing the original run's params when the workflow execution has already closed" do
    asset = create(:asset, scope: @project)
    repository = create(:repository, scope: @project, integration: create(:integration, company: @company))
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user,
      mode: "interactive", step_overrides: { @step1.id.to_s => { "auto_run" => false } },
      input_asset_ids: [ asset.id ], repository_ids: [ repository.id ], agent_runtime: "claude_code",
      shared_context: { "requested_model" => "opus" })
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed", error_message: "Some error")

    TemporalService.stubs(:workflow_open?).with("workflow-execution-#{run.id}").returns(false)
    TemporalService.expects(:send_signal).never
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    result = nil
    assert_difference("WorkflowRun.count", 1) do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    assert result[:ok]

    new_run = result[:run]
    assert new_run.persisted?
    assert_not_equal run.id, new_run.id
    assert_equal @workflow.id, new_run.workflow_id
    assert_equal "interactive", new_run.mode
    assert_equal({ @step1.id.to_s => { "auto_run" => false } }, new_run.step_overrides)
    assert_equal [ asset.id ], new_run.input_asset_ids
    assert_equal [ repository.id ], new_run.repository_ids
    assert_equal "claude_code", new_run.agent_runtime
    assert_equal "opus", new_run.shared_context["requested_model"]
    assert_equal "retry", new_run.source
    assert_equal run, new_run.retried_from_run

    # The old failed run is left exactly as it was.
    run.reload
    assert_equal "failed", run.state
    assert_equal "failed", step_run.reload.state
  end

  test "a run that was already retried is not retried again while its retry is open" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    first = WorkflowService.retry_step(step_run: step_run)
    assert first[:ok], first.inspect

    again = nil
    assert_no_difference("WorkflowRun.count") { again = WorkflowService.retry_step(step_run: step_run) }
    assert_equal({ ok: false, error: WorkflowService::RETRY_STILL_OPEN }, again)

    newest = first[:run]
    newest.update_columns(state: "failed")
    assert WorkflowService.retry_step(step_run: create(:step_run, workflow_run: newest, step: @step1, state: "failed"))[:ok]
  end

  test "the newest run of a chain can be retried when it was cancelled" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    newest = WorkflowService.retry_step(step_run: step_run)[:run]
    newest.update_columns(state: "cancelled")

    again = WorkflowService.retry_step(step_run: create(:step_run, workflow_run: newest, step: @step1, state: "cancelled"))

    assert again[:ok], again.inspect
    assert_equal newest, again[:run].retried_from_run
  end

  test "a run that was already retried is refused before the resend question is asked" do
    server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [ { "name" => "create_invoice" } ])
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run, step: @step1)
    ActionCall.create!(step_run: step_run, target_type: "mcp_tool", mcp_server: server, tool_name: "create_invoice", effect: "write",
                       arguments: {}, attempted_at: Time.current).finish!(outcome: "succeeded")
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    assert WorkflowService.retry_step(step_run: step_run, confirm_resend: true)[:ok]

    assert_equal({ ok: false, error: WorkflowService::RETRY_STILL_OPEN }, WorkflowService.retry_step(step_run: step_run))
  end

  test "retrying a run that was already retried retries the newest run of the chain" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    second = WorkflowService.retry_step(step_run: step_run)[:run]
    second.update_columns(state: "failed")
    third = WorkflowService.retry_step(step_run: create(:step_run, workflow_run: second, step: @step1, state: "failed"))[:run]
    third.update_columns(state: "cancelled")

    result = WorkflowService.retry_step(step_run: step_run)

    assert result[:ok], result.inspect
    assert_equal third, result[:run].retried_from_run
  end

  def sent_action_call(run)
    server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing #{run.id}", snapshot_tools: [ { "name" => "create_invoice" } ])
    step_run = create(:step_run, :failed, workflow_run: run, step: @step1)
    ActionCall.create!(step_run: step_run, target_type: "mcp_tool", mcp_server: server, tool_name: "create_invoice", effect: "write",
                       arguments: {}, attempted_at: Time.current).finish!(outcome: "succeeded")
  end

  test "retrying through an older run asks about the sends of the run that would be retried" do
    first = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    first_step = create(:step_run, :failed, workflow_run: first, step: @step1)
    second = create(:workflow_run, :cancelled, workflow: @workflow, project: @project, user: @user, retried_from_run: first)
    sent_action_call(second)
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    refused = nil
    assert_no_difference("WorkflowRun.count") { refused = WorkflowService.retry_step(step_run: first_step) }
    assert_not refused[:ok]
    assert_match(/This retry would send these actions again: Billing #{second.id} · create_invoice/, refused[:error])

    confirmed = WorkflowService.retry_step(step_run: first_step, confirm_resend: true)
    assert confirmed[:ok], confirmed.inspect
    assert_equal second, confirmed[:run].retried_from_run
  end

  test "retrying the newest run instead of the one asked for says so and points to it" do
    first = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    first_step = create(:step_run, :failed, workflow_run: first, step: @step1)
    second = create(:workflow_run, :cancelled, workflow: @workflow, project: @project, user: @user, retried_from_run: first)
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    result = WorkflowService.retry_step(step_run: first_step)

    assert_equal "Run ##{first.id} was already retried, so its latest run ##{second.id} was retried.", result[:notice]
    assert_nil WorkflowService.retry_step(step_run: create(:step_run, :failed, workflow_run: result[:run], step: @step1).tap { result[:run].update_columns(state: "failed") })[:notice]
  end

  test "a retry of a run whose newest retry is running is refused" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    WorkflowService.retry_step(step_run: step_run)[:run].update_columns(state: "running")

    assert_equal({ ok: false, error: WorkflowService::RETRY_STILL_OPEN }, WorkflowService.retry_step(step_run: step_run))
  end

  test "a retry of a run whose newest retry completed is refused with that reason" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    WorkflowService.retry_step(step_run: step_run)[:run].update_columns(state: "completed")

    assert_equal({ ok: false, error: WorkflowService::RETRY_COMPLETED }, WorkflowService.retry_step(step_run: step_run))
  end

  test "enqueue refuses a second run that retries the same run" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    first = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :retry, retried_from: run)
    assert first.persisted?, first.errors.full_messages.to_sentence

    second = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :retry, retried_from: run)

    assert_not second.persisted?
    assert_equal [ "This run was already retried. Retry the latest run instead." ], second.errors.full_messages
  end

  test "retry_step reuses the original run's board_task on the new run" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, board_task: task)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")

    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    result = WorkflowService.retry_step(step_run: step_run)

    assert_equal task.id, result[:run].board_task_id
  end

  test "retry_step returns an error and creates no run when the new run fails validation" do
    # @step2 doesn't allow_non_interactive and has no override — replaying the
    # original run's non_interactive mode on a fresh start fails WorkflowService
    # .start's validate_mode! before anything is persisted or sent to Temporal.
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, mode: "non_interactive")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")

    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    result = nil
    assert_no_difference("WorkflowRun.count") do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    refute(result[:ok])
  end

  test "retry_step refuses to retry a closed run that isn't failed" do
    run = create(:workflow_run, :cancelled, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")

    TemporalService.stubs(:workflow_open?).with("workflow-execution-#{run.id}").returns(false)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    result = nil
    assert_no_difference("WorkflowRun.count") do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    refute(result[:ok])
  end

  test "retry_step discards the new step_run when the signal fails to send" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed", error_message: "Some error")

    TemporalService.stubs(:workflow_open?).with("workflow-execution-#{run.id}").returns(true)
    TemporalService.stubs(:send_signal).returns(ok: false, error: "boom")

    result = nil
    assert_no_difference("StepRun.count") do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    refute(result[:ok])
    assert_match(/boom/, result[:error])
  end

  # == skip_step ==

  test "skip_step marks skipped and sends signal" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "running")

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_skipped", step_run.id).once

    WorkflowService.skip_step(step_run: step_run, user: @user, reason: "Not needed")

    step_run.reload
    assert_equal "skipped", step_run.state
    assert_equal "Not needed", step_run.skip_reason
  end

  # == notify_container_finished ==

  test "notify_container_finished sends signal to workflow execution" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1)

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", :container_finished, step_run.id)
                   .once.returns(ok: true)

    WorkflowService.notify_container_finished(step_run: step_run)
  end

  test "a container_finished signal an open run never got is reported" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1)
    TemporalService.stubs(:send_signal).returns(ok: false, error: "unavailable")
    TemporalService.stubs(:execution_state).with("workflow-execution-#{run.id}").returns(:running)
    Sentry.expects(:capture_exception).with { |e| e.is_a?(WorkflowService::SignalLost) && e.message.include?("step_run ##{step_run.id}") }

    WorkflowService.notify_container_finished(step_run: step_run)
  end

  test "a container_finished signal to a run that has already ended is not reported" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1)
    TemporalService.stubs(:send_signal).returns(ok: false, error: "workflow execution already completed")
    TemporalService.stubs(:execution_state).returns(:closed)
    Sentry.expects(:capture_exception).never

    WorkflowService.notify_container_finished(step_run: step_run)
  end

  # == edit_approval_output ==

  def editable_approval(allow_edit: true, producer_name: "draft.md", base: 4)
    producer = create(:step, workflow: @workflow, position: base)
    approval = create(:step, workflow: @workflow, position: base + 1, kind: "approval",
                             depends_on_step_ids: [ producer.id ],
                             kind_config: allow_edit ? { "allow_edit" => true } : {})
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    producer_run = create(:step_run, workflow_run: run, step: producer, state: "completed")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")
    asset = run.workflow_run_assets.create!(
      name: producer_name, produced_by_step_run: producer_run, content_type: "text/markdown", file_size: 8,
      file: WorkflowRunAssetUploader.upload(StringIO.new("original"), :store)
    )
    [ run, producer_run, approval_run, asset ]
  end

  def edit_output(approval_run, asset, content, user: @user)
    WorkflowService.edit_approval_output(step_run: approval_run, asset: asset, user: user, content: content)
  end

  test "editing an output adds a new row with the edit trail and leaves the original alone" do
    run, producer_run, approval_run, asset = editable_approval

    result = edit_output(approval_run, asset, "edited text")

    assert result[:ok]
    edit = result[:asset]
    assert_equal [ "draft.md", producer_run.id, @user.id, asset.id ],
                 [ edit.name, edit.produced_by_step_run_id, edit.edited_by_id, edit.supersedes_id ]
    assert_not_nil edit.edited_at
    assert_equal "edited text", edit.file.read
    assert_equal 11, edit.file_size
    assert_equal "original", asset.reload.file.read
    assert_nil asset.edited_by_id
    assert_equal edit.id, run.workflow_run_assets.maximum(:id)
  end

  test "a file that a revision rewrote can no longer be edited from its older row" do
    run, producer_run, approval_run, asset = editable_approval
    revision_run = create(:step_run, workflow_run: run, step: producer_run.step, state: "completed")
    run.workflow_run_assets.create!(
      name: "draft.md", produced_by_step_run: revision_run, content_type: "text/markdown", file_size: 2,
      file: WorkflowRunAssetUploader.upload(StringIO.new("v2"), :store)
    )

    assert_no_difference -> { run.workflow_run_assets.count } do
      result = edit_output(approval_run, asset, "stale")

      assert_match(/Reload and edit the latest version/, result[:error])
    end
  end

  test "two edits chain through supersedes_id" do
    _run, _producer_run, approval_run, asset = editable_approval

    first = edit_output(approval_run, asset, "one")[:asset]
    second = edit_output(approval_run, first, "two")[:asset]

    assert_equal first.id, second.supersedes_id
    assert_equal "two", second.file.read
  end

  test "the edit is stored under the producing step run's location like a collected output" do
    run, producer_run, approval_run, asset = editable_approval

    edit = edit_output(approval_run, asset, "edited")[:asset]

    assert_match(%r{\Aworkflow_runs/#{run.id}/steps/#{producer_run.id}/}, edit.file.id)
  end

  test "an edit appends to the step note instead of overwriting it" do
    _run, _producer_run, approval_run, asset = editable_approval
    approval_run.update!(step_note: "Earlier note")

    edit_output(approval_run, asset, "edited")

    assert_equal "Earlier note\nEdited #{@user.name}: draft.md", approval_run.reload.step_note
  end

  test "approving or rejecting after an edit keeps the Edited line in the note" do
    TemporalService.stubs(:send_signal)
    { approve: 30, reject: 40 }.each do |decision, base|
      _run, _producer_run, approval_run, asset = editable_approval(base: base)
      edit_output(approval_run, asset, "edited")

      WorkflowService.resolve_approval(step_run: approval_run, user: @user, decision: decision, note: "ok")

      note = approval_run.reload.step_note.to_s + approval_run.error_message.to_s
      assert_includes note, "Edited #{@user.name}: draft.md", decision.to_s
      assert_includes note, decision == :approve ? "Approved by" : "Rejected by"
    end
  end

  test "editing a row that was already superseded is refused and the chain stays linear" do
    _run, _producer_run, approval_run, asset = editable_approval

    first = edit_output(approval_run, asset, "one")[:asset]
    stale = edit_output(approval_run, asset, "two")

    assert_match(/changed.*reload/i, stale[:error])
    assert_equal [ first.id ], WorkflowRunAsset.where(supersedes_id: asset.id).pluck(:id)
    assert_equal 2, approval_run.workflow_run.workflow_run_assets.count
  end

  test "an asset of another run is refused" do
    _run, _producer_run, approval_run, _asset = editable_approval
    _other_run, _other_producer_run, _other_approval, foreign = editable_approval(base: 20)

    assert_match(/not an output of a step this approval waits on/, edit_output(approval_run, foreign, "x")[:error])
  end

  test "an asset with no producing step run is refused" do
    run, _producer_run, approval_run, _asset = editable_approval
    orphan = create(:workflow_run_asset, workflow_run: run, name: "orphan.md")

    assert_match(/not an output of a step this approval waits on/, edit_output(approval_run, orphan, "x")[:error])
  end

  test "an edit is refused once the approval is no longer waiting" do
    _run, _producer_run, approval_run, asset = editable_approval
    approval_run.update_columns(state: "completed")

    assert_equal "This approval was already resolved.", edit_output(approval_run, asset, "x")[:error]
  end

  test "an edit is refused when the step does not allow editing" do
    _run, _producer_run, approval_run, asset = editable_approval(allow_edit: false)

    assert_match(/does not allow editing/, edit_output(approval_run, asset, "x")[:error])
  end

  test "an edit is refused for an output that is not from a direct dependency" do
    run, _producer_run, approval_run, _asset = editable_approval
    stranger = create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow, position: 9), state: "completed")
    foreign = run.workflow_run_assets.create!(
      name: "x.md", produced_by_step_run: stranger, content_type: "text/markdown", file_size: 1,
      file: WorkflowRunAssetUploader.upload(StringIO.new("x"), :store)
    )

    assert_match(/not an output of a step this approval waits on/, edit_output(approval_run, foreign, "y")[:error])
  end

  test "an edit is refused for a file that is not .md or .txt" do
    _run, _producer_run, approval_run, asset = editable_approval(producer_name: "data.csv")

    assert_match(/Only .md and .txt/, edit_output(approval_run, asset, "a,b")[:error])
  end

  test "an edit is refused over 200 KB and for invalid UTF-8" do
    _run, _producer_run, approval_run, asset = editable_approval

    assert_match(/200 KB/, edit_output(approval_run, asset, "a" * ((200 * 1024) + 1))[:error])
    assert_match(/valid UTF-8/, edit_output(approval_run, asset, "ab\xFF".b)[:error])
    assert_equal 1, approval_run.workflow_run.workflow_run_assets.count
  end

  test "an edit is refused for a user who cannot control the run" do
    _run, _producer_run, approval_run, asset = editable_approval
    stranger = create(:user, :with_company)

    assert_match(/not allowed/, edit_output(approval_run, asset, "x", user: stranger)[:error])
    assert_equal 1, approval_run.workflow_run.workflow_run_assets.count
  end

  private

  def parked_approval
    step = create(:step, workflow: @workflow, position: 3, kind: "approval")
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    [ run, create(:step_run, workflow_run: run, step: step, state: "waiting_input") ]
  end
end
