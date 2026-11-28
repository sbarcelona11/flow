# frozen_string_literal: true

require "test_helper"

module Actions
  class BlockCheckStoredTest < ActiveSupport::TestCase
    SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "string" }, "mode" => { "type" => "string" } } }.freeze
    CONFIG = { "type" => "object",
               "properties" => { "query" => { "type" => "string" }, "mode" => { "type" => "string", "enum" => %w[fast slow] } } }.freeze

    setup do
      @company = create(:company)
      @project = create(:project, company: @company, owner: create(:user, company: @company))
      @workflow = create(:workflow, scope: @project)
      @upstream = create(:step, workflow: @workflow, name: "Upstream", position: 1)
      @server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [
        { "name" => "search", "input_schema" => SCHEMA, "annotations" => { "readOnlyHint" => true } }
      ])
      manifest = { "kind" => "block", "namespace" => "acme", "slug" => "lookup", "version" => 1, "label" => "lookup", "executor" => "action",
                   "ports" => { "in" => {}, "out" => { "hits" => "aixle/string@1" } }, "config" => CONFIG,
                   "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => "search" } }
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "lookup", manifest: manifest)
    end

    def errors_for(bindings, mode: "{{port:m}}")
      config = { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "search", "effect" => "read",
                 "arguments" => { "query" => "x", "mode" => mode }, "block" => "acme/lookup@1" }
      with_feature(:workflow_action_steps, true, company: @company) do
        build(:step, workflow: @workflow, position: 2, kind: "action", agent: nil, kind_config: config, port_bindings: bindings).tap(&:valid?).errors
      end
    end

    test "a literal is checked against the block's own settings" do
      assert_empty errors_for({ "m" => { "literal" => "fast" } })[:base]
      assert_match(/Arguments don't match block/, errors_for({ "m" => { "literal" => "bogus" } })[:base].to_sentence)
    end

    test "an output or context source stays a placeholder and an unbound port is not judged" do
      assert_empty errors_for({ "m" => { "output" => { "step" => @upstream.id, "file" => "a.json" } } })[:base]
      assert_empty errors_for({ "m" => { "context" => "period.day" } })[:base]
      assert_empty errors_for({})[:base]
    end
  end
end
