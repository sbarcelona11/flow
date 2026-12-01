# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckBranchesTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
    @c = make("Is LinkedIn on", kind: "action", agent: nil,
                                kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
    @then_step = make("Draft post", deps: [ @c ], branch: { @c => "then" }, output_asset_specs: [ { "name" => "post.md" } ])
    @else_step = make("Draft mail", deps: [ @c ], branch: { @c => "else" }, output_asset_specs: [ { "name" => "mail.md" } ])
  end

  def make(name, deps: [], branch: nil, **attrs)
    edges = { depends_on_step_ids: deps.map(&:id), branch_dependencies: branch&.to_h { |step, verdict| [ step.id.to_s, verdict ] } }
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) { @workflow.steps.create!(name: name, **edges, **attrs) }
    end
  end

  def maybe_dead
    DataFlow::Check.for_workflow(@workflow.reload, project: @project).warnings.select { |issue| issue.code == "output_maybe_dead" }
  end

  test "reading an output of the other branch warns" do
    reader = make("Publish", deps: [ @else_step ], branch: nil, instructions: "Use {{output:#{@then_step.id}:post.md}}")

    found = maybe_dead

    assert_equal [ reader.id.to_s ], found.map(&:step_key)
    assert_equal "warning", found.first.severity
    assert_equal "Draft post runs only on the then branch of Is LinkedIn on; this step may find its output missing.", found.first.message
  end

  test "a step on no branch of the condition reading a branch step warns" do
    reader = make("Publish", deps: [ @c ], instructions: "{{output:#{@then_step.id}:post.md}}")

    assert_equal [ reader.id.to_s ], maybe_dead.map(&:step_key)
  end

  test "the warning sits on the field that reads the output" do
    make("Publish", deps: [ @else_step ], instructions: "Use {{output:#{@then_step.id}:post.md}}")
    make("Fetch", deps: [ @else_step ], kind: "action", agent: nil,
                  kind_config: { "target" => "transform", "expression" => "a", "output_name" => "t.json",
                                 "arguments" => { "a" => "{{output:#{@then_step.id}:post.md}}" } })
    make("Bound", deps: [ @else_step ], instructions: "Use {{port:text}}",
                  port_bindings: { "text" => { "output" => { "step" => @then_step.id, "file" => "post.md" } } })

    assert_equal [ "arguments", "bindings.text", "instructions" ], maybe_dead.map(&:field).sort
  end

  test "a join reading both branches warns once per producer" do
    make("Publish", deps: [ @then_step, @else_step ],
                    instructions: "{{output:#{@then_step.id}:post.md}} {{output:#{@then_step.id}:post.md}} {{output:#{@else_step.id}:mail.md}}")

    assert_equal [ "Draft post runs only on the then branch of Is LinkedIn on; this step may find its output missing.",
                   "Draft mail runs only on the else branch of Is LinkedIn on; this step may find its output missing." ],
                 maybe_dead.map(&:message).sort_by { |m| m.start_with?("Draft post") ? 0 : 1 }
  end

  test "reading an output of a step on the same branch does not warn" do
    make("Publish", deps: [ @then_step ], instructions: "{{output:#{@then_step.id}:post.md}}")

    assert_empty maybe_dead
  end

  test "reading an output from before the condition does not warn" do
    early = make("Early", output_asset_specs: [ { "name" => "early.md" } ])
    gated = make("Gated", deps: [ early ])
    make("Publish", deps: [ gated, @then_step ], branch: nil, instructions: "{{output:#{early.id}:early.md}}")

    assert_empty maybe_dead
  end

  test "an output binding from the other branch warns" do
    reader = make("Publish", deps: [ @else_step ], instructions: "Use {{port:doc}}",
                              port_bindings: { "doc" => { "output" => { "step" => @then_step.id.to_s, "file" => "post.md" } } })

    assert_equal [ reader.id.to_s ], maybe_dead.map(&:step_key)
  end

  test "an action argument reading the other branch warns" do
    server = create(:mcp_server, :with_tool_schemas, scope: @project, snapshot_tools: [
      { "name" => "search", "input_schema" => { "type" => "object", "properties" => { "query" => { "type" => "string" } } },
        "annotations" => { "readOnlyHint" => true } }
    ])
    reader = make("Look up", deps: [ @else_step ], kind: "action", agent: nil,
                             kind_config: { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "search", "effect" => "read",
                                            "arguments" => { "query" => "{{output:#{@then_step.id}:post.md}}" } })

    assert_equal [ reader.id.to_s ], maybe_dead.map(&:step_key)
  end

  test "an unsaved payload is checked the same way" do
    payload = { "steps" => [
      { "key" => "1", "name" => "Is LinkedIn on", "kind" => "action", "kind_config" => @c.kind_config },
      { "key" => "2", "name" => "Draft post", "depends_on_step_ids" => [ "1" ], "branch_dependencies" => { "1" => "then" },
        "output_asset_specs" => [ { "name" => "post.md" } ] },
      { "key" => "3", "name" => "Publish", "depends_on_step_ids" => [ "1" ], "branch_dependencies" => { "1" => "else" },
        "instructions" => "{{output:2:post.md}}" }
    ] }

    found = DataFlow::Check.for_payload(@workflow, payload, project: @project).warnings.select { |issue| issue.code == "output_maybe_dead" }

    assert_equal [ "3" ], found.map(&:step_key)
  end

  test "a workflow without conditions has no such warning" do
    wf = create(:workflow, scope: @project)
    a = wf.steps.create!(name: "A", output_asset_specs: [ { "name" => "a.md" } ])
    wf.steps.create!(name: "B", depends_on_step_ids: [ a.id ], instructions: "{{output:#{a.id}:a.md}}")

    assert_empty DataFlow::Check.for_workflow(wf.reload, project: @project).warnings.select { |issue| issue.code == "output_maybe_dead" }
  end
end
