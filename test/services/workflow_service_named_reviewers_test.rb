# frozen_string_literal: true

require "test_helper"

class WorkflowServiceNamedReviewersTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @starter = create(:user, company: @company)
    @ana = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @admin)
    [ @starter, @ana ].each { |user| @project.add_collaborator(user) }
    @workflow = create(:workflow, scope: @project)
    @run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @starter)
    @step = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil,
                          kind_config: { "allow_edit" => true })
    @step_run = create(:step_run, workflow_run: @run, step: @step, state: "waiting_input", reviewer_user_ids: [ @ana.id ])
    TemporalService.stubs(:send_signal).returns({ ok: true })
  end

  test "the first decision wins" do
    assert_equal({ ok: true }, WorkflowService.resolve_approval(step_run: @step_run, user: @ana, decision: :approve))
    assert_equal({ ok: false, error: WorkflowService::APPROVAL_RESOLVED },
                 WorkflowService.resolve_approval(step_run: @step_run.reload, user: @admin, decision: :approve))
  end

  test "the starter can't approve, reject, revise, edit or skip" do
    refusal = Approvals::Deciders.refusal(@step_run)
    TemporalService.expects(:send_signal).never

    assert_equal({ ok: false, error: refusal }, WorkflowService.resolve_approval(step_run: @step_run, user: @starter, decision: :approve))
    assert_equal({ ok: false, error: refusal }, WorkflowService.resolve_approval(step_run: @step_run, user: @starter, decision: :reject))
    assert_equal({ ok: false, error: refusal }, WorkflowService.resolve_approval(step_run: @step_run, user: @starter, decision: :revise, instruction: "x"))
    assert_equal({ ok: false, error: refusal }, WorkflowService.skip_step(step_run: @step_run, user: @starter))
    asset = create_asset
    assert WorkflowService.edit_approval_output(step_run: @step_run, asset: asset, user: @starter, content: "x")[:error].present?
    assert_equal [ "waiting_input", nil ], [ @step_run.reload.state, @step_run.decision ]
  end

  test "a listed reviewer decides, and an admin too" do
    assert_equal({ ok: true }, WorkflowService.skip_step(step_run: @step_run, user: @ana))
    assert_equal "skipped", @step_run.reload.state

    other = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, position: 4, kind: "approval", agent: nil),
                              state: "waiting_input", reviewer_user_ids: [ @ana.id ])
    assert_equal({ ok: true }, WorkflowService.resolve_approval(step_run: other, user: @admin, decision: :approve))
    assert_equal "completed", other.reload.state
  end

  test "a skip after an approve, a reject or another skip is refused and leaves the state" do
    WorkflowService.resolve_approval(step_run: @step_run, user: @ana, decision: :approve)
    assert_equal({ ok: false, error: WorkflowService::APPROVAL_RESOLVED }, WorkflowService.skip_step(step_run: @step_run.reload, user: @admin))
    assert_equal "completed", @step_run.reload.state

    @step_run.update!(state: "waiting_input")
    WorkflowService.resolve_approval(step_run: @step_run, user: @ana, decision: :reject)
    assert_equal({ ok: false, error: WorkflowService::APPROVAL_RESOLVED }, WorkflowService.skip_step(step_run: @step_run.reload, user: @ana))
    assert_equal "failed", @step_run.reload.state

    @step_run.update!(state: "waiting_input")
    WorkflowService.skip_step(step_run: @step_run, user: @ana)
    assert_equal({ ok: false, error: WorkflowService::APPROVAL_RESOLVED }, WorkflowService.skip_step(step_run: @step_run.reload, user: @admin))
  end

  test "an approve after a skip is refused" do
    WorkflowService.skip_step(step_run: @step_run, user: @ana)
    assert_equal({ ok: false, error: WorkflowService::APPROVAL_RESOLVED },
                 WorkflowService.resolve_approval(step_run: @step_run.reload, user: @admin, decision: :approve))
    assert_equal "skipped", @step_run.reload.state
  end

  test "two reviewers racing: the second decision loses whichever it is" do
    @step_run.update!(reviewer_user_ids: [ @ana.id, @admin.id ])
    stale = StepRun.find(@step_run.id)
    assert_equal({ ok: true }, WorkflowService.resolve_approval(step_run: @step_run, user: @ana, decision: :approve))
    assert_equal({ ok: false, error: WorkflowService::APPROVAL_RESOLVED }, WorkflowService.skip_step(step_run: stale, user: @admin))
    assert_equal "completed", @step_run.reload.state
  end

  test "a pending approval whose step names reviewers can't be skipped by the starter or an admin" do
    @step.update!(kind_config: @step.kind_config.merge("reviewers" => [ { "type" => "user", "id" => @ana.id } ]))
    pending = create(:step_run, workflow_run: @run, step: @step, state: "pending")
    TemporalService.expects(:send_signal).never

    starter = WorkflowService.skip_step(step_run: pending, user: @starter)
    admin = WorkflowService.skip_step(step_run: pending, user: @admin)
    ana = WorkflowService.skip_step(step_run: pending, user: @ana)

    assert_equal [ false, false, false ], [ starter[:ok], admin[:ok], ana[:ok] ]
    assert_equal "pending", pending.reload.state
  end

  test "a pending approval whose step names no reviewers is skipped as before" do
    plain = create(:step, workflow: @workflow, position: 5, kind: "approval", agent: nil)
    pending = create(:step_run, workflow_run: @run, step: plain, state: "pending")

    assert_equal({ ok: true }, WorkflowService.skip_step(step_run: pending, user: @starter))
  end

  test "a listed reviewer can skip the approval but not an agent step of the run" do
    agent_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, position: 2), state: "running")

    result = WorkflowService.skip_step(step_run: agent_run, user: @ana)

    refute result[:ok]
    assert_equal "running", agent_run.reload.state
    assert_equal({ ok: true }, WorkflowService.skip_step(step_run: agent_run, user: @starter))
  end

  test "without reviewers the starter decides as before" do
    @step_run.update!(reviewer_user_ids: nil)
    assert_equal({ ok: true }, WorkflowService.resolve_approval(step_run: @step_run, user: @starter, decision: :approve))
  end

  test "a skip by someone who may not act is refused without a user either" do
    assert_raises(ArgumentError) { WorkflowService.skip_step(step_run: @step_run) }
  end

  private

  def create_asset
    producer = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, position: 3), state: "completed")
    @step.update!(depends_on_step_ids: [ producer.step_id ])
    @run.workflow_run_assets.create!(name: "draft.md", produced_by_step_run: producer, content_type: "text/markdown", file_size: 1,
                                     file: WorkflowRunAssetUploader.upload(StringIO.new("x"), :store))
  end
end
