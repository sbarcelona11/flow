# frozen_string_literal: true

require "test_helper"

class StepRunWorkflowTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project, name: "Parent")
    inputs = [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true },
               { "name" => "month", "label" => "Month", "type" => "aixle/string@1", "required" => false, "default" => "2026-11" } ]
    @body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
  end

  def run_step(**config)
    kind_config = { "workflow_id" => @body.id, "inputs" => { "client" => { "literal" => "Acme" } } }.merge(config.stringify_keys)
    Step.new(workflow: @workflow, name: "Run report", kind: "run_workflow", kind_config: kind_config)
  end

  def enabled(action: true, logic: true, &)
    with_feature(:workflow_action_steps, action, company: @company) { with_feature(:workflow_control_nodes, logic, company: @company, &) }
  end

  def messages(step)
    enabled { step.valid? }
    step.errors[:kind_config]
  end

  test "the flag gates the kind" do
    step = run_step
    enabled(logic: false) { step.valid? }
    assert_includes step.errors[:kind], "Logic nodes are not enabled for this company."

    action_off = run_step
    enabled(action: false) { action_off.valid? }
    assert_includes action_off.errors[:kind], "Action steps are not enabled for this company."

    on = run_step
    enabled { on.valid? }
    assert_empty on.errors[:kind]
    assert_empty on.errors[:kind_config]
  end

  test "a saved step still saves its other edits with the flag off" do
    step = enabled { create(:step, workflow: @workflow, kind: "run_workflow", agent: nil, kind_config: run_step.kind_config) }

    with_feature(:workflow_control_nodes, false, company: @company) { step.update!(name: "Renamed") }

    assert_equal "Renamed", step.reload.name
  end

  test "it is sessionless and its settings are normalised" do
    step = run_step(unknown: "dropped")
    step.assign_attributes(agent_id: create(:agent).id, preferred_model: "x", budget_cents: 5, tool_ids: [ 1 ], input_asset_specs: [ { "name" => "a" } ])
    enabled { step.valid? }

    assert_empty step.errors.full_messages
    assert_equal %w[inputs output_name workflow_id], step.kind_config.keys.sort
    assert_equal "run", step.kind_config["output_name"]
    assert_nil step.agent_id
    assert_nil step.preferred_model
    assert_nil step.budget_cents
    assert_empty step.tool_ids
    assert_empty step.input_asset_specs
    assert_predicate step, :allow_non_interactive
    assert_not_predicate step, :runs_session?
  end

  test "the workflow id is an integer when given" do
    assert_includes messages(run_step(workflow_id: "7")), "workflow_id must be an integer"
    assert_empty messages(run_step(workflow_id: nil, inputs: {}))
  end

  test "the per-child cap follows the budget rules" do
    assert_empty messages(run_step(budget_cents: 500))
    assert_includes messages(run_step(budget_cents: 0)), "budget_cents must be an integer between 1 and #{Budgets::MAX_CENTS}"
    assert_includes messages(run_step(budget_cents: "5")), "budget_cents must be an integer between 1 and #{Budgets::MAX_CENTS}"
  end

  test "the output folder is a plain relative name" do
    assert_includes messages(run_step(output_name: "../up")), "output_name must be a plain relative file name"
    assert_empty messages(run_step(output_name: "reports"))
  end

  test "for each is refused until it ships" do
    assert_includes messages(run_step(for_each: { "items" => { "context" => "input.list" } })), "For each is not available yet."
  end

  test "inputs must be the body's run inputs" do
    assert_includes messages(run_step(inputs: { "client" => { "literal" => "Acme" }, "region" => { "literal" => "EU" } })),
                    "inputs: Report has no run input named region"
    assert_includes messages(run_step(inputs: {})), "inputs: Report needs a value for the run input client"
    assert_includes messages(run_step(inputs: { "client" => { "context" => "Not A Key" } })).join, "port client context must be a context key"
    assert_empty messages(run_step(inputs: { "client" => { "context" => "input.client" }, "month" => { "literal" => "2026-12" } }))
    source = create(:step, workflow: @workflow, name: "Source", position: 1)
    assert_empty messages(run_step(inputs: { "client" => { "output" => { "step" => source.id, "file" => "client.txt" } } }))
  end

  test "a literal must coerce to the input's type" do
    inputs = [ { "name" => "count", "label" => "Count", "type" => "aixle/integer@1", "required" => true } ]
    body = create(:workflow, scope: @project, name: "Counter", config: { "inputs" => inputs })

    bad = run_step(workflow_id: body.id, inputs: { "count" => { "literal" => "many" } })
    assert_includes messages(bad), "inputs: count must be a whole number"
    assert_empty messages(run_step(workflow_id: body.id, inputs: { "count" => { "literal" => "3" } }))
  end

  test "collect takes at most 20 outputs of body steps" do
    assert_empty messages(run_step(collect: [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ]))

    names = (1..21).map { |n| "f#{n}.md" }
    many = create(:step, workflow: @body, name: "Many", position: 2, output_asset_specs: names.map { |name| { "name" => name } })
    twenty = names.first(20).map { |name| { "step_key" => many.id.to_s, "output_name" => name } }
    assert_empty messages(run_step(collect: twenty))
    assert_includes messages(run_step(collect: twenty + [ { "step_key" => many.id.to_s, "output_name" => names.last } ])), "collect can name at most 20 outputs"

    assert_includes messages(run_step(collect: [ { "step_key" => @write.id.to_s, "output_name" => "nope.md" } ])), "collect: Report has no output nope.md on that step"
    assert_includes messages(run_step(collect: [ { "step_key" => "999999", "output_name" => "report.md" } ])), "collect: Report has no step 999999"
    assert_includes messages(run_step(collect: [ { "step_key" => @write.id.to_s } ])), "collect must be a list of {step_key, output_name}"
  end

  test "two collected outputs may not share a name" do
    second = create(:step, workflow: @body, name: "Second", position: 2, output_asset_specs: [ { "name" => "report.md" } ])
    collect = [ @write, second ].map { |step| { "step_key" => step.id.to_s, "output_name" => "report.md" } }

    assert_includes messages(run_step(collect: collect)), "collect names report.md twice"
  end

  test "the declared outputs are the collected files under the output folder" do
    step = run_step(collect: [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ], output_name: "reports")
    enabled { step.valid? }

    assert_equal [ { "name" => "reports/report.md" } ], step.output_asset_specs
  end

  test "a body that is not found leaves the body checks to the workflow check" do
    step = run_step(workflow_id: 0, inputs: { "anything" => { "literal" => "x" } })

    assert_empty messages(step)
  end
end
