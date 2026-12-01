# frozen_string_literal: true

require "test_helper"

# A Run a workflow step's inputs read files of earlier steps like action arguments and block bindings do: the step must run
# before it and declare the file, and a reference that names no step of this workflow is refused, not skipped.
class DataFlow::RunWorkflowInputsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @actor = Versions::Actor.ui(@user)
    inputs = [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => inputs })
    @workflow = create(:workflow, scope: @project, name: "Monthly")
    @source = create(:step, workflow: @workflow, name: "Source", position: 1, output_asset_specs: [ { "name" => "client.txt" } ])
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def node(step: @source.id, file: "client.txt", depends_on: [ @source.id ])
    enabled do
      @workflow.steps.create!(name: "Run report", kind: "run_workflow", depends_on_step_ids: depends_on,
                              kind_config: { "workflow_id" => @body.id, "inputs" => { "client" => { "output" => { "step" => step, "file" => file } } } })
    end
  end

  def check = DataFlow::Check.for_workflow(@workflow.reload, project: @project)

  def refusal
    error = assert_raises(ActiveRecord::RecordInvalid) { enabled { Versions.verify!(@workflow.reload) } }
    error.record.errors.full_messages.to_sentence
  end

  test "an upstream step's declared file is accepted" do
    node

    assert_empty check.errors.select { |issue| issue.field.to_s.start_with?("inputs.") }
    assert_nothing_raised { enabled { Versions.verify!(@workflow.reload) } }
  end

  test "a step that does not run before it is refused" do
    node(depends_on: [])

    issue = check.binding_reference_issues.sole
    assert_equal [ "output_not_upstream", "inputs.client" ], [ issue.code, issue.field ]
    assert_match(/does not run before it/, refusal)
  end

  test "a file the step does not declare is refused" do
    node(file: "other.txt")

    assert_equal [ "output_undeclared" ], check.binding_reference_issues.map(&:code)
    assert_match(/does not declare as an output/, refusal)
  end

  test "a draft key left over is refused, not skipped" do
    node(step: "new-1")

    assert_equal [ "ref_missing" ], check.binding_reference_issues.map(&:code)
    assert_match(/no longer in this workflow/, refusal)
  end

  test "another workflow's step is refused" do
    other = create(:step, workflow: create(:workflow, scope: @project, name: "Elsewhere"), name: "Elsewhere", output_asset_specs: [ { "name" => "client.txt" } ])
    node(step: other.id)

    assert_equal [ "ref_missing" ], check.binding_reference_issues.map(&:code)
  end

  test "a step can't read its own output" do
    step = node
    step.update_columns(output_asset_specs: [ { "name" => "client.txt" } ], kind_config: step.kind_config.merge("inputs" => { "client" => { "output" => { "step" => step.id, "file" => "client.txt" } } }))

    assert_equal [ "output_not_upstream" ], check.binding_reference_issues.map(&:code)
  end

  test "every write path runs the check: a save that leaves the binding upstream-less is refused" do
    node
    error = assert_raises(ActiveRecord::RecordInvalid) do
      enabled { Versions.save!(@workflow, actor: @actor) { @workflow.steps.find_by!(name: "Run report").update_columns(depends_on_step_ids: []) } }
    end

    assert_match(/does not run before it/, error.record.errors.full_messages.to_sentence)
  end

  test "the builder payload names the draft key it binds to" do
    payload = { "steps" => [
      { "key" => "new-1", "name" => "Late", "output_asset_specs" => [ { "name" => "late.txt" } ] },
      { "key" => "new-2", "name" => "Run", "kind" => "run_workflow", "depends_on_step_ids" => [],
        "kind_config" => { "workflow_id" => @body.id, "inputs" => { "client" => { "output" => { "step" => "new-1", "file" => "late.txt" } } } } }
    ] }
    issue = DataFlow::Check.for_payload(@workflow, payload, project: @project).issues.find { |found| found.field == "inputs.client" }

    assert_equal "output_not_upstream", issue.code
  end
end
