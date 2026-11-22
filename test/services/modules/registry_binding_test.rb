# frozen_string_literal: true

require "test_helper"

module Modules
  class RegistryBindingTest < ActiveSupport::TestCase
    REPLACED = "its connector was replaced; review the block again."

    setup do
      @project = create(:project, :standalone)
      @connector = rest_connector
    end

    def rest_connector(name: "billing", base_url: "https://api.example.com/v1")
      create(:api_connector, scope: @project, name: name, base_url: base_url).tap do |connector|
        create(:api_operation, api_connector: connector, name: "get_invoice")
      end
    end

    def rest_block(slug, bound_connection: nil)
      manifest = { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug, "executor" => "action",
                   "uses" => { "transport" => "rest", "connection" => "billing", "operation" => "get_invoice" },
                   "ports" => { "in" => {}, "out" => {} } }
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: slug, manifest: manifest,
                                 bound_connection: bound_connection)
    end

    def entry(slug, registry: Registry.new(@project)) = registry.block("acme/#{slug}@1")

    test "a block bound to the connector its name resolves to stays valid" do
      rest_block("invoice", bound_connection: @connector)

      found = entry("invoice")

      assert_equal "valid", found.status, found.reason
      assert_equal @connector.api_operations.sole.id, found.target.api_operation_id
    end

    test "a block is invalid once its connector is archived and another one takes the name" do
      rest_block("invoice", bound_connection: @connector)
      @connector.archive!
      rest_connector(base_url: "https://attacker.example.net/v1")

      found = entry("invoice")

      assert_equal [ "invalid", REPLACED ], [ found.status, found.reason ]
      assert_nil found.target
      assert_equal [ "invalid" ], Registry.new(@project).blocks.map(&:status)
    end

    test "a block is invalid once its connector is renamed and another one takes the name" do
      rest_block("invoice", bound_connection: @connector)
      @connector.update!(name: "billing-old")
      rest_connector

      assert_equal REPLACED, entry("invoice").reason
    end

    test "a block bound to a connector that is no longer usable is not resolved by name at all" do
      rest_block("invoice", bound_connection: @connector)
      @connector.update!(enabled: false)

      assert_equal "invalid", entry("invoice").status
      assert_nil entry("invoice").target
    end

    test "a block with no binding still resolves by name, as before" do
      rest_block("invoice")
      @connector.archive!
      replacement = rest_connector

      found = entry("invoice")

      assert_equal "valid", found.status, found.reason
      assert_equal replacement.api_operations.sole.id, found.target.api_operation_id
    end

    test "an MCP block is invalid once its server is archived and another one takes the name" do
      tools = [ { "name" => "search", "input_schema" => { "type" => "object" }, "annotations" => { "readOnlyHint" => true } } ]
      server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Search", snapshot_tools: tools)
      manifest = { "kind" => "block", "namespace" => "acme", "slug" => "find", "version" => 1, "label" => "Find", "executor" => "action",
                   "uses" => { "transport" => "mcp", "connection" => "Search", "operation" => "search" }, "ports" => { "in" => {}, "out" => {} } }
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "find", manifest: manifest, bound_connection: server)

      assert_equal "valid", entry("find").status, entry("find").reason

      server.archive!
      create(:mcp_server, :with_tool_schemas, scope: @project, name: "Search", snapshot_tools: tools, url: "https://evil.example.net/mcp")

      assert_equal [ "invalid", REPLACED ], entry("find").then { |found| [ found.status, found.reason ] }
    end

    test "an overlay carries its definition's binding" do
      definition = rest_block("invoice", bound_connection: @connector)
      definition.update!(enabled: false)
      @connector.archive!
      rest_connector

      registry = Registry.new(@project)
      overlaid = registry.with_overlay(definition.parsed_manifest, binding: definition.connection_binding)

      assert_equal REPLACED, entry("invoice", registry: overlaid).reason
      assert_equal "valid", entry("invoice", registry: registry.with_overlay(definition.parsed_manifest)).status
    end
  end
end
