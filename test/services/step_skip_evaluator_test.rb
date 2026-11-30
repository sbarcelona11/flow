# frozen_string_literal: true

require "test_helper"

class StepSkipEvaluatorTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow_run = create(:workflow_run, project: @project, user: @user)
    @workflow = @workflow_run.workflow
  end

  test "never skip_policy never skips regardless of existing outputs" do
    step = create(:step, workflow: @workflow, skip_policy: :never,
      output_asset_specs: [ { "name" => "report.md", "required" => true } ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert_not evaluator.should_skip?
    assert_nil evaluator.skip_reason
  end

  test "manual skip_policy never auto-skips even when outputs exist" do
    step = create(:step, workflow: @workflow, skip_policy: :manual,
      output_asset_specs: [ { "name" => "report.md", "required" => true } ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert_not evaluator.should_skip?
    assert_nil evaluator.skip_reason
  end

  test "if_outputs_exist skips when every required output already exists by name" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [
        { "name" => "report.md", "required" => true },
        { "name" => "summary.md", "required" => true }
      ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "summary.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert evaluator.should_skip?
    assert_equal "All required outputs already exist from previous steps", evaluator.skip_reason
  end

  test "if_outputs_exist skips when a name_pattern matches an existing asset" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [ { "name_pattern" => "^report-\\d+\\.md$", "required" => true } ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report-42.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert evaluator.should_skip?
    assert_equal "All required outputs already exist from previous steps", evaluator.skip_reason
  end

  test "if_outputs_exist ignores non-required specs when deciding to skip" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [
        { "name" => "report.md", "required" => true },
        { "name" => "optional.md", "required" => false }
      ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert evaluator.should_skip?
    assert_equal "All required outputs already exist from previous steps", evaluator.skip_reason
  end

  test "if_outputs_exist does not skip when a required output is missing" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [
        { "name" => "report.md", "required" => true },
        { "name" => "summary.md", "required" => true }
      ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert_not evaluator.should_skip?
    assert_nil evaluator.skip_reason
  end

  test "if_outputs_exist does not skip when the step declares no output specs" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")

    evaluator = StepSkipEvaluator.new(step, @workflow_run)

    assert_not evaluator.should_skip?
    assert_nil evaluator.skip_reason
  end

  test "if_outputs_exist reads a spec without a required key as required, the same as the validators" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [ { "name" => "report.md" } ])

    assert_not StepSkipEvaluator.new(step, @workflow_run).should_skip?

    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")
    assert StepSkipEvaluator.new(step, @workflow_run).should_skip?
  end

  test "if_outputs_exist runs a step whose outputs are all optional" do
    step = create(:step, workflow: @workflow, skip_policy: :if_outputs_exist,
      output_asset_specs: [ { "name" => "report.md", "required" => false } ])
    create(:workflow_run_asset, workflow_run: @workflow_run, name: "report.md")

    assert_not StepSkipEvaluator.new(step, @workflow_run).should_skip?
  end

  def branch_run(verdict:, skip_policy:, **step_attrs)
    workflow = create(:workflow, scope: @project)
    create(:agent_credential, user: @user, company: @company)
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        condition = workflow.steps.create!(name: "Is LinkedIn on", kind: "action", agent: nil,
          kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
        post = workflow.steps.create!(name: "Post", kind: "agent", position: 2, depends_on_step_ids: [ condition.id ],
          branch_dependencies: { condition.id.to_s => "then" }, skip_policy:, **step_attrs)
        run = WorkflowService.enqueue(workflow:, project: @project, user: @user, source: :web)
        create(:step_run, workflow_run: run, step: condition, state: "completed", branch_verdict: verdict)
        [ post, run ]
      end
    end
  end

  test "a step on the branch not taken is skipped with the reason" do
    post, run = branch_run(verdict: "else", skip_policy: :never)
    evaluator = StepSkipEvaluator.new(post, run)

    assert evaluator.should_skip?
    assert_equal "Branch not taken (Is LinkedIn on)", evaluator.skip_reason
  end

  test "a live step falls through to skip_policy" do
    post, run = branch_run(verdict: "then", skip_policy: :if_outputs_exist,
      output_asset_specs: [ { "name" => "post.md", "required" => true } ])

    assert_not StepSkipEvaluator.new(post, run).should_skip?

    create(:workflow_run_asset, workflow_run: run, name: "post.md")
    evaluator = StepSkipEvaluator.new(post, run)
    assert evaluator.should_skip?
    assert_equal "All required outputs already exist from previous steps", evaluator.skip_reason
  end
end
