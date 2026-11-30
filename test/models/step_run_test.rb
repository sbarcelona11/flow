# frozen_string_literal: true

require "test_helper"

class StepRunTest < ActiveSupport::TestCase
  # A cancelled step with no message reads as "someone clicked cancel" — wrong to show
  # a user whose account simply ran out of credit.
  test "mark_cancelled! records the reason it was given" do
    step_run = create(:step_run)

    step_run.mark_cancelled!("You've hit your individual spend limit")

    assert_equal "cancelled", step_run.reload.state
    assert_equal "You've hit your individual spend limit", step_run.error_message
  end

  test "mark_cancelled! without a reason leaves any earlier message alone" do
    step_run = create(:step_run, error_message: "Earlier detail")

    step_run.mark_cancelled!

    assert_equal "cancelled", step_run.reload.state
    assert_equal "Earlier detail", step_run.error_message
  end
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @step = create(:step, workflow: @workflow)
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    @step_run = create(:step_run, workflow_run: @run, step: @step)
  end

  # --- budget cap ---

  test "a new step run copies the step's cap and keeps it when the step is edited" do
    @step.update!(budget_cents: 250)

    created = @run.step_runs.create!(step: @step)
    @step.update!(budget_cents: 900)

    assert_equal 250, created.reload.budget_cents
    assert_equal 900, StepRun.next_attempt!(workflow_run: @run, step: @step).budget_cents
  end

  # --- revisions ---

  test "a revision attempt carries the reviewer's instruction and names the approval it answers" do
    approval = create(:step, workflow: @workflow, kind: "approval", agent: nil, depends_on_step_ids: [ @step.id ],
                             kind_config: { "max_revisions" => 1 })
    approval_run = create(:step_run, workflow_run: @run, step: approval, state: "waiting_input",
                                     decision: "revised", revision_instruction: "Shorter")

    revision = StepRun.next_attempt!(workflow_run: @run, step: @step, revision_of: approval_run)

    assert_equal [ "Shorter", approval_run.id ], [ revision.revision_instruction, revision.revision_of_step_run_id ]
  end

  # Otherwise an on_failure retry or a team handoff of a revision runs without the feedback.
  test "a retry of a revision keeps the reviewer's instruction, and an approval's next attempt does not take one" do
    approval = create(:step, workflow: @workflow, kind: "approval", agent: nil, depends_on_step_ids: [ @step.id ],
                             kind_config: { "max_revisions" => 1 })
    approval_run = create(:step_run, workflow_run: @run, step: approval, state: "completed",
                                     decision: "revised", revision_instruction: "Shorter")
    StepRun.next_attempt!(workflow_run: @run, step: @step, revision_of: approval_run).mark_failed!("boom")

    retry_run = StepRun.next_attempt!(workflow_run: @run, step: @step)
    reopened = StepRun.next_attempt!(workflow_run: @run, step: approval)

    assert_equal "Shorter", retry_run.revision_instruction
    assert_nil retry_run.revision_of_step_run_id
    assert_nil reopened.revision_instruction
    assert_nil StepRun.next_attempt!(workflow_run: create(:workflow_run, :running, project: @project, workflow: @workflow,
                                                                                    user: @user), step: @step).revision_instruction
  end

  test "a step run for an uncapped step has no cap" do
    assert_nil @step_run.budget_cents
  end

  # --- mark_failed! ---

  test "mark_failed! transitions to failed state" do
    @step_run.mark_failed!("something went wrong")
    assert_equal "failed", @step_run.reload.state
    assert_equal "something went wrong", @step_run.error_message
    assert_not_nil @step_run.completed_at
  end

  test "mark_failed! with no message leaves error_message nil" do
    @step_run.mark_failed!
    assert_equal "failed", @step_run.reload.state
    assert_nil @step_run.error_message
  end

  test "mark_failed! with error_category stores the category" do
    @step_run.mark_failed!("quota exceeded by account", error_category: :quota_exceeded)
    @step_run.reload
    assert_equal "failed", @step_run.state
    assert_equal "quota_exceeded", @step_run.error_category
  end

  test "mark_failed! without error_category leaves error_category nil" do
    @step_run.mark_failed!("generic error")
    @step_run.reload
    assert_nil @step_run.error_category
  end

  test "unfinished covers pending, running and waiting_input steps only" do
    run = create(:workflow_run)
    steps = %w[pending running waiting_input completed failed skipped cancelled].index_with do |state|
      create(:step_run, workflow_run: run).tap { |step_run| step_run.update_columns(state: state) }
    end

    assert_equal %w[pending running waiting_input].map { |s| steps[s].id }.sort, run.step_runs.unfinished.pluck(:id).sort
  end

  test "done covers completed and skipped steps only" do
    run = create(:workflow_run)
    steps = %w[pending running waiting_input completed failed skipped cancelled].index_with do |state|
      create(:step_run, workflow_run: run).tap { |step_run| step_run.update_columns(state: state) }
    end

    assert_equal %w[completed skipped].map { |s| steps[s].id }.sort, run.step_runs.done.pluck(:id).sort
  end

  test "a branch verdict is then, else or nothing" do
    step_run = create(:step_run)

    %w[then else].each { |verdict| assert step_run.update(branch_verdict: verdict), verdict }
    assert step_run.update(branch_verdict: nil)
    assert_not step_run.update(branch_verdict: "maybe")
  end
end
