# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckForEachTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @actor = Versions::Actor.ui(@user)
    @body = body_workflow("Per item", type: "aixle/record@1")
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @workflow = create(:workflow, scope: @project, name: "Monthly")
    @source = create(:step, workflow: @workflow, name: "Source", position: 1, output_asset_specs: [ { "name" => "list.json" } ])
  end

  def body_workflow(name, type:)
    inputs = [ { "name" => "item", "label" => "Item", "type" => type, "required" => true } ]
    create(:workflow, scope: @project, name: name, config: { "inputs" => inputs })
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def loop_node(items: { "output" => { "step" => @source.id, "file" => "list.json" } }, depends_on: [ @source.id ], body: @body)
    enabled do
      @workflow.steps.create!(name: "Each", kind: "run_workflow", depends_on_step_ids: depends_on,
                              kind_config: { "workflow_id" => body.id, "for_each" => { "items" => items } })
    end
  end

  def check(**options) = DataFlow::Check.for_workflow(@workflow.reload, project: @project, **options)

  def on_items(found) = found.select { |issue| issue.field == "for_each.items" }

  def refusal
    error = assert_raises(ActiveRecord::RecordInvalid) { enabled { Versions.verify!(@workflow.reload) } }
    error.record.errors.full_messages.to_sentence
  end

  test "an upstream step's declared file is accepted" do
    loop_node

    assert_empty on_items(check.issues)
    assert_nothing_raised { enabled { Versions.verify!(@workflow.reload) } }
  end

  test "a list from a step that does not run before it is refused" do
    loop_node(depends_on: [])

    issue = on_items(check.binding_reference_issues).sole
    assert_equal "output_not_upstream", issue.code
    assert_match(/does not run before it/, refusal)
  end

  test "a file the step does not declare, a missing step and another workflow's step are refused" do
    loop_node(items: { "output" => { "step" => @source.id, "file" => "other.json" } })
    assert_equal [ "output_undeclared" ], on_items(check.binding_reference_issues).map(&:code)

    @workflow.steps.find_by!(name: "Each").update_columns(kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => "new-1", "file" => "list.json" } } } })
    assert_equal [ "ref_missing" ], on_items(check.binding_reference_issues).map(&:code)

    elsewhere = create(:step, workflow: body_workflow("Elsewhere", type: "aixle/record@1"), name: "Elsewhere", output_asset_specs: [ { "name" => "list.json" } ])
    @workflow.steps.find_by!(name: "Each").update_columns(kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => elsewhere.id, "file" => "list.json" } } } })
    assert_equal [ "ref_missing" ], on_items(check.binding_reference_issues).map(&:code)
  end

  test "a step can't repeat over its own output" do
    node = loop_node
    node.update_columns(output_asset_specs: [ { "name" => "list.json" } ],
                        kind_config: node.kind_config.merge("for_each" => { "items" => { "output" => { "step" => node.id, "file" => "list.json" } } }))

    assert_equal [ "output_not_upstream" ], on_items(check.binding_reference_issues).map(&:code)
  end

  test "the builder payload names the draft key the list comes from" do
    payload = { "steps" => [
      { "key" => "new-1", "name" => "Late", "output_asset_specs" => [ { "name" => "late.json" } ] },
      { "key" => "new-2", "name" => "Each", "kind" => "run_workflow", "depends_on_step_ids" => [],
        "kind_config" => { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => "new-1", "file" => "late.json" } } } } }
    ] }
    issue = on_items(DataFlow::Check.for_payload(@workflow, payload, project: @project).issues).sole

    assert_equal "output_not_upstream", issue.code
  end

  test "a context list nothing provides is warned about, not refused" do
    loop_node(items: { "context" => "input.list" }, depends_on: [])

    issue = on_items(check(context_keys: []).issues).sole
    assert_equal [ "warning", "context_unavailable" ], [ issue.severity, issue.code ]
    assert_empty on_items(check(context_keys: [ "input.list" ]).issues)
  end

  test "a list of records feeds a body that takes records, a list of numbers does not" do
    loop_node(items: { "context" => "input.list" }, depends_on: [])

    assert_empty on_items(check(context_keys: [ "input.list" ], context_types: { "input.list" => "list<aixle/record@1>" }).errors)
    issue = on_items(check(context_keys: [ "input.list" ], context_types: { "input.list" => "list<aixle/integer@1>" }).errors).sole
    assert_equal [ "type_mismatch", "The items of this list are whole number values, but the workflow you repeat takes a record for each item." ], [ issue.code, issue.message ]
  end

  test "a list of text does not feed a body whose item takes a record" do
    loop_node(items: { "context" => "input.list" }, depends_on: [])

    issue = on_items(check(context_keys: [ "input.list" ], context_types: { "input.list" => "list<aixle/string@1>" }).errors).sole
    assert_equal "The items of this list are text values, but the workflow you repeat takes a record for each item.", issue.message
  end

  test "the item list of a For each is a list of records another For each can repeat over" do
    first = loop_node
    second = enabled do
      @workflow.steps.create!(name: "Then each", kind: "run_workflow", depends_on_step_ids: [ first.id ],
                              kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => first.id, "file" => "run/items.json" } } } })
    end

    assert_empty check.errors.select { |issue| issue.step_key == second.id.to_s }

    numbers = body_workflow("Numbers", type: "aixle/integer@1")
    second.update_columns(kind_config: second.kind_config.merge("workflow_id" => numbers.id))
    issue = on_items(check.errors).sole
    assert_equal [ "type_mismatch", "The workflow you repeat needs a run input named item that takes a record." ], [ issue.code, issue.message ]
  end

  test "a collected list of a For each is a list of records another For each can repeat over" do
    first = enabled do
      @workflow.steps.create!(name: "First", kind: "run_workflow", depends_on_step_ids: [ @source.id ],
                              kind_config: { "workflow_id" => @body.id, "collect" => [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ],
                                             "for_each" => { "items" => { "output" => { "step" => @source.id, "file" => "list.json" } } } })
    end
    second = enabled do
      @workflow.steps.create!(name: "Then each", kind: "run_workflow", depends_on_step_ids: [ first.id ],
                              kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => first.id, "file" => "run/report.md.json" } } } })
    end

    assert_empty check.errors.select { |issue| issue.step_key == second.id.to_s }
  end

  test "a single value is not a list" do
    loop_node(items: { "context" => "input.list" }, depends_on: [])

    issue = on_items(check(context_keys: [ "input.list" ], context_types: { "input.list" => "aixle/string@1" }).errors).sole
    assert_equal [ "type_mismatch", "input.list is text, not a list, so \"Each\" can't repeat over it." ], [ issue.code, issue.message ]
  end

  test "a type mismatch of the list is refused on every write" do
    loop_node(items: { "context" => "input.list" }, depends_on: [])

    assert_includes check(context_types: { "input.list" => "list<aixle/integer@1>" }).binding_reference_issues.map(&:code), "type_mismatch"
  end

  test "reading a step of the repeated workflow is refused and points at the collected output" do
    loop_node
    reader = @workflow.steps.create!(name: "Reader", kind: "agent", instructions: "Summarise {{output:#{@write.id}:report.md}}",
                                     depends_on_step_ids: [ @workflow.steps.find_by!(name: "Each").id ])

    issue = check.errors.find { |found| found.step_key == reader.id.to_s }

    assert_equal "body_output_not_collected", issue.code
    assert_equal "\"Reader\" reads \"Write\"'s output from inside Per item; use the For each step's collected output instead.", issue.message
    assert_includes DataFlow::Check::REFERENCE_CODES, issue.code
  end

  test "an action argument and a run input read the same way" do
    each = loop_node
    reader = enabled do
      @workflow.steps.create!(name: "Reader", kind: "action", depends_on_step_ids: [ each.id ],
                              kind_config: { "target" => "transform", "expression" => "rows", "arguments" => { "rows" => "{{output:#{@write.id}:report.md}}" } })
    end
    enabled do
      @workflow.steps.create!(name: "Other", kind: "run_workflow", depends_on_step_ids: [ each.id ],
                              kind_config: { "workflow_id" => body_workflow("Another", type: "aixle/string@1").id,
                                             "inputs" => { "item" => { "output" => { "step" => @write.id, "file" => "report.md" } } } })
    end

    codes = check.errors.map { |found| [ found.step_key, found.code, found.field ] }

    assert_includes codes, [ reader.id.to_s, "body_output_not_collected", "arguments" ]
    assert_includes codes, [ @workflow.steps.find_by!(name: "Other").id.to_s, "body_output_not_collected", "inputs.item" ]
    error = assert_raises(ActiveRecord::RecordInvalid) { Actions::OutputReferences.verify!(@workflow.reload) }
    assert_match(/from inside Per item; use the For each step's collected output instead/, error.record.errors.full_messages.to_sentence)
  end

  test "a step of a workflow that is not repeated is still just missing" do
    other = body_workflow("Not repeated", type: "aixle/record@1")
    inner = create(:step, workflow: other, name: "Inner", position: 1, output_asset_specs: [ { "name" => "x.md" } ])
    loop_node
    reader = @workflow.steps.create!(name: "Reader", kind: "agent", instructions: "{{output:#{inner.id}:x.md}}")

    assert_equal [ "ref_missing" ], check.errors.select { |found| found.step_key == reader.id.to_s }.map(&:code)
  end

  test "a body of another company or another project never gives out a name" do
    other_company = create(:company)
    elsewhere = create(:project, company: other_company, owner: create(:user, company: other_company))
    sibling = create(:project, company: @company, owner: @user)
    [ elsewhere, sibling ].each do |project|
      foreign = create(:workflow, scope: project, name: "SECRET-WORKFLOW")
      inner = create(:step, workflow: foreign, name: "SECRET-STEP", position: 1, output_asset_specs: [ { "name" => "x.md" } ])
      payload = { "steps" => [
        { "key" => "1", "name" => "Each", "kind" => "run_workflow", "kind_config" => { "workflow_id" => foreign.id, "for_each" => { "items" => { "context" => "input.list" } } } },
        { "key" => "2", "name" => "Reader", "instructions" => "{{output:#{inner.id}:x.md}}", "depends_on_step_ids" => [ "1" ] }
      ] }

      issues = DataFlow::Check.for_payload(@workflow, payload, project: @project).issues.select { |found| found.step_key == "2" }

      assert_equal [ "ref_missing" ], issues.map(&:code)
      assert_not_includes issues.to_json, "SECRET"
    end
  end

  test "an archived body is not a body either" do
    @body.update_columns(deleted_at: Time.current)
    loop_node
    reader = @workflow.steps.create!(name: "Reader", kind: "agent", instructions: "{{output:#{@write.id}:report.md}}")

    assert_equal [ "ref_missing" ], check.errors.select { |found| found.step_key == reader.id.to_s }.map(&:code)
  end

  test "a draft body is not a body either, for the reads of its steps or for the type of its item" do
    loop_node(items: { "context" => "input.list" }, depends_on: [])
    reader = @workflow.steps.create!(name: "Reader", kind: "agent", instructions: "{{output:#{@write.id}:report.md}}")
    @body.update_columns(draft_of_id: @workflow.id)

    assert_equal [ "ref_missing" ], check(context_keys: [ "input.list" ]).errors.select { |found| found.step_key == reader.id.to_s }.map(&:code)
    @body.update_columns(draft_of_id: nil, config: { "inputs" => [ { "name" => "item", "label" => "Item", "type" => "aixle/integer@1", "required" => true } ] })
    assert_equal [ "type_mismatch" ], on_items(check(context_keys: [ "input.list" ], context_types: { "input.list" => "list<aixle/record@1>" }).errors).map(&:code)
    @body.update_columns(draft_of_id: @workflow.id)
    assert_empty on_items(check(context_keys: [ "input.list" ], context_types: { "input.list" => "list<aixle/record@1>" }).errors)
  end
end
