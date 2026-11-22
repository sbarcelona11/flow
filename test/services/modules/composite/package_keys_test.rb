# frozen_string_literal: true

require "test_helper"

module Modules
  module Composite
    class PackageKeysTest < ActiveSupport::TestCase
      include CompositeHelper

      Namer = Struct.new(:project, :connector_key) do
        def agent(id) = "agent_#{id}"
        def row(kind, id) = kind == :config_items ? ConfigItem.find(id).name : "#{kind}_#{id}"

        def rest_operation(id)
          operation = ApiOperation.find(id)
          { "api_connector" => connector_key, "api_operation" => operation.name }
        end
      end

      setup do
        build_composite_project
        @agent = create(:agent, scope: @project)
        @config = create(:config_item, scope: @project, name: "TEAM_NAME")
        @steps = [
          { "key" => "think", "kind" => "agent", "name" => "Think", "agent_id" => @agent.id, "config_item_ids" => [ @config.id ],
            "instructions" => "Use {{config_item:#{@config.id}}} and {{output:fetch:invoice.json}}",
            "sub_steps" => [ { "name" => "Check", "instructions" => "Read {{asset:7}}" } ], "depends_on" => [ "fetch" ] },
          { "key" => "fetch", "kind" => "action", "name" => "Fetch",
            "kind_config" => { "target" => "rest_operation", "api_operation_id" => @operation.id, "effect" => "read",
                               "output_name" => "invoice.json", "arguments" => { "note" => "see {{tool:9}}" } } }
        ]
      end

      test "ids become package keys and no id is left" do
        keyed = PackageKeys.to_keys(@steps, Namer.new(@project, "billing"))

        think, fetch = keyed
        assert_equal "agent_#{@agent.id}", think["agent"]
        assert_equal [ "TEAM_NAME" ], think["config_items"]
        assert_equal "Use {{config_item:TEAM_NAME}} and {{output:fetch:invoice.json}}", think["instructions"]
        assert_equal "Read {{asset:assets_7}}", think["sub_steps"].first["instructions"]
        assert_equal({ "target" => "rest_operation", "api_connector" => "billing", "api_operation" => "get_invoice", "effect" => "read",
                       "output_name" => "invoice.json", "arguments" => { "note" => "see {{tool:tools_9}}" } }, fetch["kind_config"])
        assert_not_includes JSON.generate(keyed), "_id"
        assert_equal @agent.id, @steps.first["agent_id"], "the originals are not touched"
      end

      test "keys map back to the ids of the rows an install created" do
        keyed = PackageKeys.to_keys(@steps, Namer.new(@project, "billing"))

        back = PackageKeys.to_ids(keyed, agents: { "agent_#{@agent.id}" => @agent.id }, config_items: { "TEAM_NAME" => @config.id },
                                         assets: { "assets_7" => 70 }, tools: { "tools_9" => 90 },
                                         api_operations: { [ "billing", "get_invoice", nil ] => @operation.id })

        assert_equal @steps.first["agent_id"], back.first["agent_id"]
        assert_equal [ @config.id ], back.first["config_item_ids"]
        assert_equal "Use {{config_item:#{@config.id}}} and {{output:fetch:invoice.json}}", back.first["instructions"]
        assert_equal "Read {{asset:70}}", back.first["sub_steps"].first["instructions"]
        assert_equal @operation.id, back.last["kind_config"]["api_operation_id"]
        assert_equal "see {{tool:90}}", back.last["kind_config"]["arguments"]["note"]
        assert_not PackageKeys.keyed?(back.first)
      end

      test "a key that names no installed row is refused, never guessed" do
        keyed = PackageKeys.to_keys(@steps, Namer.new(@project, "billing"))

        error = assert_raises(PackageKeys::Unmapped) { PackageKeys.to_ids(keyed, agents: {}) }
        assert_match(/agent/, error.message)
        error = assert_raises(PackageKeys::Unmapped) do
          PackageKeys.to_ids(keyed, agents: { "agent_#{@agent.id}" => @agent.id }, config_items: { "TEAM_NAME" => @config.id },
                                    assets: { "assets_7" => 7 }, tools: { "tools_9" => 9 })
        end
        assert_match(/get_invoice/, error.message)
      end

      test "a dependency's operation is addressed by its package" do
        namer = Namer.new(@project, "billing")
        def namer.rest_operation(id) = { "api_connector" => "billing", "api_operation" => ApiOperation.find(id).name, "package" => "acme/billing" }

        keyed = PackageKeys.to_keys(@steps, namer)
        back = PackageKeys.to_ids(keyed, agents: { "agent_#{@agent.id}" => 1 }, config_items: { "TEAM_NAME" => 2 }, assets: { "assets_7" => 3 },
                                         tools: { "tools_9" => 4 }, api_operations: { [ "billing", "get_invoice", "acme/billing" ] => 5 })

        assert_equal "acme/billing", keyed.last.dig("kind_config", "package")
        assert_equal 5, back.last.dig("kind_config", "api_operation_id")
      end

      def plain_fetch = @steps.last.deep_merge("kind_config" => { "arguments" => { "note" => "none" } })

      test "a composite that names keys is not usable in a project, and one mapped back expands" do
        manifest = { "kind" => "block", "namespace" => "acme", "slug" => "keyed", "version" => 1, "label" => "Keyed", "executor" => "composite",
                     "ports" => { "in" => {}, "out" => { "invoice" => { "step" => "fetch", "output" => "invoice.json" } } },
                     "graph" => { "steps" => PackageKeys.to_keys([ plain_fetch ], Namer.new(@project, "billing")) } }

        refused = build(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "keyed", manifest: manifest)
        assert_not refused.valid?
        assert_match(/names package keys/, refused.errors[:manifest].to_sentence)

        installed = manifest.merge("graph" => { "steps" => PackageKeys.to_ids(manifest["graph"]["steps"], api_operations: { [ "billing", "get_invoice", nil ] => @operation.id }) })
        stamp_composite(installed)
        result = Expander.new(project: @project, ref: "acme/keyed@1").call

        assert_equal @operation.id, result.steps.sole["kind_config"]["api_operation_id"]
      end
    end
  end
end
