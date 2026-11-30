# frozen_string_literal: true

require "test_helper"

class Actions::PipelineConditionTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
  end

  def start(expression, arguments: {})
    config = { "target" => "condition", "effect" => "read", "expression" => expression, "output_name" => "condition.json",
               "arguments" => arguments }
    run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))
    Actions::Pipeline.start(step_run: run, kind_config: config, depends_on_step_ids: [])
    run.reload
  end

  test "a condition step completes with its verdict and output" do
    run = start("a > `2`", arguments: { "a" => 1 })

    assert_equal [ "completed", "else" ], [ run.state, run.branch_verdict ]
    assert_equal({ "result" => false }, JSON.parse(@run.workflow_run_assets.find_by!(name: "condition.json").file.read))
    assert_equal "then", start("a > `2`", arguments: { "a" => 3 }).branch_verdict
  end

  test "a non-boolean result fails the step and records no verdict" do
    run = start("a", arguments: { "a" => 1 })

    assert_equal [ "failed", "action_failed" ], [ run.state, run.error_category ]
    assert_equal "The condition gave a number, not true or false", run.error_message
    assert_nil run.branch_verdict
    assert_nil @run.workflow_run_assets.find_by(name: "condition.json")
  end

  test "another action never records a verdict" do
    config = { "target" => "transform", "effect" => "read", "expression" => "`true`", "output_format" => "json", "output_name" => "t.json",
               "arguments" => {} }
    run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))
    Actions::Pipeline.start(step_run: run, kind_config: config, depends_on_step_ids: [])

    assert_nil run.reload.branch_verdict
  end

  test "complete! gives a verdict only for true or false and fails closed for anything else" do
    config = { "target" => "condition", "effect" => "read", "output_name" => "condition.json" }
    outcomes = [ true, false, "yes", 1, nil, [ true ] ].map do |result|
      run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow), state: "running")
      call = ActionCall.create!(step_run: run, target_type: "condition", effect: "read", arguments: {}, attempted_at: Time.current)
      Actions::StepRunOutcome.complete!(run, call, config, { "result" => result }) { |_| nil }
      run.reload
      [ run.state, run.branch_verdict ]
    end

    assert_equal [ %w[completed then], %w[completed else] ] + ([ [ "failed", nil ] ] * 4), outcomes
  end

  test "a non-boolean verdict leaves no succeeded action call" do
    config = { "target" => "condition", "effect" => "read", "output_name" => "condition.json" }
    run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow), state: "running")
    call = ActionCall.create!(step_run: run, target_type: "condition", effect: "read", arguments: {}, attempted_at: Time.current)

    Actions::StepRunOutcome.complete!(run, call, config, { "result" => "yes" }) { |_| nil }

    assert_equal "failed", run.reload.state
    assert_equal "failed", call.reload.outcome
  end
end
