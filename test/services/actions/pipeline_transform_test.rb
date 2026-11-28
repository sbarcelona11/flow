# frozen_string_literal: true

require "test_helper"

class Actions::PipelineTransformTest < ActiveSupport::TestCase
  ROWS = [ { "region" => "EU", "amount" => 10 }, { "region" => "US", "amount" => 5 }, { "region" => "EU", "amount" => 20 } ].freeze

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    @producer = create(:step, workflow: @workflow, name: "Fetch")
    producer_run = create(:step_run, workflow_run: @run, step: @producer, state: :completed)
    Actions::OutputWriter.write!(step_run: producer_run, name: "rows.json", payload: ROWS)
  end

  def config(expression, output_name: "eu.json", **extra)
    { "target" => "transform", "effect" => "read", "expression" => expression, "output_format" => "json", "output_name" => output_name,
      "arguments" => { "rows" => "{{output:#{@producer.id}:rows.json}}" } }.merge(extra.stringify_keys)
  end

  def start(kind_config)
    run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))
    Actions::Pipeline.start(step_run: run, kind_config: kind_config, depends_on_step_ids: [])
    run.reload
  end

  test "a transform reads an upstream file and writes its result" do
    run = start(config("rows[?region=='EU']"))

    assert_equal "completed", run.state
    asset = @run.workflow_run_assets.find_by!(name: "eu.json")
    assert_equal ROWS.values_at(0, 2), JSON.parse(asset.file.read)
    call = ActionCall.last
    assert_equal [ "transform", "read", "succeeded" ], [ call.target_type, call.effect, call.outcome ]
  end

  test "a failing expression fails the step and writes nothing" do
    run = start(config("round(rows, `2`)"))

    assert_equal [ "failed", "action_failed" ], [ run.state, run.error_category ]
    assert run.error_message.start_with?("The expression failed")
    assert_nil @run.workflow_run_assets.find_by(name: "eu.json")
  end

  test "a result that JSON cannot encode fails the step instead of leaving the outcome unknown" do
    run = start(config("diff(`1e400`, `1e400`)", output_name: "n.json"))

    assert_equal [ "failed", "action_failed" ], [ run.state, run.error_category ]
    assert_equal "failed", ActionCall.last.outcome
  end

  test "a text transform writes a text file" do
    run = start(config("join(', ', rows[].region)", output_name: "regions.txt", output_format: "text"))

    assert_equal "completed", run.state
    assert_equal "EU, US, EU", @run.workflow_run_assets.find_by!(name: "regions.txt").file.read
  end
end
