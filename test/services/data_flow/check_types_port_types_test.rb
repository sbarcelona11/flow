# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckTypesPortTypesTest < ActiveSupport::TestCase
  USE_SCHEMA = { "type" => "object", "properties" => { "doc" => { "type" => "string", "x-type" => "aixle/file@1" },
                                                      "text" => { "type" => "string", "x-type" => "aixle/string@1" } } }.freeze

  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
    @server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [
      { "name" => "make", "annotations" => { "readOnlyHint" => true } },
      { "name" => "use", "input_schema" => USE_SCHEMA, "annotations" => { "readOnlyHint" => true } }
    ])
    define_block("use", "use", { "in" => {}, "out" => { "done" => "aixle/string@1" } }, USE_SCHEMA)
  end

  def define_block(slug, operation, ports, config = nil)
    manifest = { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug, "executor" => "action",
                 "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => operation }, "ports" => ports,
                 **{ "config" => config }.compact }
    create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: slug, manifest: manifest)
  end

  def action(name, block, arguments, tool:, output_name:, depends_on: [])
    with_feature(:workflow_action_steps, true, company: @company) do
      create(:step, workflow: @workflow, name: name, kind: "action", agent: nil, depends_on_step_ids: depends_on,
                    kind_config: { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => tool, "effect" => "read",
                                   "arguments" => arguments, "block" => block, "output_name" => output_name })
    end
  end

  def mismatches(type, argument)
    define_block("make", "make", { "in" => {}, "out" => { "doc" => type } })
    producer = action("Make", "acme/make@1", {}, tool: "make", output_name: "doc.json")
    action("Use", "acme/use@1", { argument => "{{output:#{producer.id}:doc.json}}" }, tool: "use", output_name: "done.json", depends_on: [ producer.id ])
    DataFlow::Check.for_workflow(@workflow.reload, project: @project).issues.select { |issue| issue.code == "type_mismatch" }
  end

  test "text into a file argument passes" do
    assert_empty mismatches("aixle/string@1", "doc")
  end

  test "a date feeding text passes and an integer into a number would too" do
    assert_empty mismatches("aixle/date@1", "text")
  end

  test "an integer feeding a text argument is a mismatch, as the step would fail on the parsed JSON" do
    assert_equal 1, mismatches("aixle/integer@1", "text").size
  end

  test "a record feeding a file is still a mismatch" do
    assert_equal 1, mismatches("aixle/record@1", "doc").size
  end
end
