# frozen_string_literal: true

require "test_helper"

# Who an approval asks, and whether a step run is an approval at all, is fixed
# when the step run is created from the run's own steps, not read from the live
# step the starter can edit while the run is going.
class ApprovalSnapshotTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @starter = create(:user, company: @company)
    @ana = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @admin)
    [ @starter, @ana ].each { |user| @project.add_collaborator(user) }
    create(:agent_credential, user: @starter, company: @company)
    @workflow = create(:workflow, scope: @project)
    create(:step, workflow: @workflow, position: 1)
    @reviewers = [ { "type" => "user", "id" => @ana.id } ]
    @approval = create(:step, workflow: @workflow, position: 2, kind: "approval", agent: nil, kind_config: { "reviewers" => @reviewers })
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal).returns({ ok: true })
    Rails.logger.stubs(:info)
  end

  def start_run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @starter, source: :web)

  def pending_approval(run = start_run) = run.step_runs.find_by!(step: @approval)

  def starter_skip(step_run) = WorkflowService.skip_step(step_run: step_run.reload, user: @starter)

  def open_approval(step_run, config)
    Activities::Workflow::OpenApprovalActivity.new.execute("step_run_id" => step_run.id, "kind_config" => config)
  end

  def start_config = @approval.reload.kind_config

  test "the step run records the approval and its reviewers when the run starts" do
    assert_equal({ "reviewers" => @reviewers }, pending_approval.approval_snapshot)
  end

  test "removing the reviewers mid-run does not let the starter skip the approval" do
    step_run = pending_approval
    config = start_config
    @approval.update!(kind_config: config.merge("reviewers" => []))

    refute starter_skip(step_run)[:ok]
    assert_equal "pending", step_run.reload.state

    assert_enqueued_emails(1) { open_approval(step_run, config) }
    assert_equal [ @ana.id ], step_run.reload.reviewer_user_ids
  end

  test "changing the step's kind mid-run does not make the approval a skippable step" do
    step_run = pending_approval
    @approval.update_columns(kind: "agent", kind_config: {})

    refute starter_skip(step_run)[:ok]
    assert_equal "pending", step_run.reload.state
  end

  test "an edit that is restored changes nothing" do
    step_run = pending_approval
    config = start_config
    @approval.update!(kind_config: config.merge("reviewers" => []))
    refute starter_skip(step_run)[:ok]
    @approval.update!(kind_config: config)

    assert_enqueued_emails(1) { open_approval(step_run, config) }
    assert_equal [ @ana.id ], step_run.reload.reviewer_user_ids
    refute starter_skip(step_run)[:ok]
  end

  test "reviewers added mid-run do not bind a run that started without them" do
    @approval.update!(kind_config: {})
    step_run = pending_approval
    config = start_config
    @approval.update!(kind_config: config.merge("reviewers" => @reviewers))

    assert_nil step_run.approval_snapshot["reviewers"]
    assert_enqueued_emails(0) { open_approval(step_run, config) }
    assert_nil step_run.reload.reviewer_user_ids
  end

  test "an approval without reviewers is still skippable by the starter while pending" do
    @approval.update!(kind_config: {})

    assert starter_skip(pending_approval)[:ok]
  end

  test "a retry in place and the next version keep the first snapshot" do
    step_run = pending_approval
    @approval.update!(kind_config: start_config.merge("reviewers" => []))
    step_run.update!(state: "failed")

    retried = StepRun.next_attempt!(workflow_run: step_run.workflow_run, step: @approval)
    assert_equal({ "reviewers" => @reviewers }, retried.approval_snapshot)
    refute starter_skip(retried)[:ok]

    retried.update!(state: "waiting_input", decision: "revised")
    next_version = StepRun.next_attempt!(workflow_run: step_run.workflow_run, step: @approval)
    refute starter_skip(next_version)[:ok]
    assert_equal "pending", next_version.reload.state
  end

  test "a step added after the run started is snapshotted when its step run is created" do
    run = start_run
    late = create(:step, workflow: @workflow, position: 3, kind: "approval", agent: nil, kind_config: { "reviewers" => @reviewers })

    step_run = run.step_runs.create!(step: late)

    assert_equal({ "reviewers" => @reviewers }, step_run.approval_snapshot)
  end

  test "a step run of an agent step has no snapshot" do
    assert_nil start_run.step_runs.find_by!(step: @workflow.steps.first).approval_snapshot
  end
end
