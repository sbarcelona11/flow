# frozen_string_literal: true

require "test_helper"

module Modules
  class BuiltinBlocksTest < ActiveSupport::TestCase
    include CompositeHelper

    setup do
      build_composite_project
      @target = create(:workflow, scope: @project, name: "Target")
    end

    test "built-in blocks load from config/modules/aixle/blocks as aixle composites" do
      assert_includes BuiltinBlocks.all.map(&:key), "aixle/wait-then-continue@1"
      BuiltinBlocks.all.each do |manifest|
        assert_equal [ "aixle", "block", "composite" ], [ manifest.namespace, manifest.kind, manifest.executor ]
      end
      assert_equal "aixle/wait-then-continue@1", BuiltinBlocks.find("aixle/wait-then-continue@1").key
      assert_nil BuiltinBlocks.find("aixle/nope@1")
    end

    def base = BuiltinBlocks.find("aixle/wait-then-continue@1").to_h.deep_dup

    def refusal(data)
      manifest = Manifest.from_hash(data)
      assert_raises(Manifest::Invalid) { BuiltinBlocks.check!(manifest) }
    end

    def with_step(**fields) = base.tap { |m| m["graph"]["steps"][0].merge!(fields) }

    test "check! refuses every forbidden step field" do
      BuiltinBlocks::FORBIDDEN_STEP_FIELDS.each do |field|
        data = with_step(field => 1)
        stub = Struct.new(:key, :namespace, :kind, :executor, :graph, :ports).new(
          "aixle/wait-then-continue@1", "aixle", "block", "composite", data["graph"], data["ports"]
        )
        error = assert_raises(Manifest::Invalid, field) { BuiltinBlocks.check!(stub) }
        assert_includes error.message, field
      end
    end

    test "check! refuses resource-bearing kind_config keys on any step kind" do
      values = { "mcp_server_id" => 1, "tool_id" => 1, "api_operation_id" => 1, "package" => "acme/pack", "mcp_server" => "billing",
                 "api_connector" => "billing", "tool" => "search", "block" => "acme/lookup@1", "target" => "mcp_tool" }
      values.each do |field, value|
        %w[wait approval].each do |kind|
          refusal(with_step("kind" => kind, "kind_config" => { field => value }))
        end
      end
    end

    test "check! allows only each control kind's own kind_config keys" do
      refusal(with_step("kind_config" => { "delay_seconds" => 60, "allow_edit" => true }))
      refusal(with_step("kind" => "approval", "kind_config" => { "delay_seconds" => 60 }))
      approval = with_step("kind" => "approval", "kind_config" => { "allow_edit" => true, "timeout_seconds" => 3600, "on_timeout" => "skip" })
      assert BuiltinBlocks.check!(Manifest.from_hash(approval))
    end

    test "check! refuses a block outside aixle, a non-block kind and a non-composite executor" do
      refusal(base.merge("namespace" => "acme"))
      assert_raises(Manifest::Invalid) do
        BuiltinBlocks.check!(Struct.new(:key, :namespace, :kind, :executor).new("aixle/x@1", "aixle", "type", "composite"))
      end
      assert_raises(Manifest::Invalid) do
        BuiltinBlocks.check!(Struct.new(:key, :namespace, :kind, :executor).new("aixle/x@1", "aixle", "block", "action"))
      end
    end

    test "check! refuses an action step" do
      refusal(with_step("kind" => "action", "kind_config" => rest_config("read")))
    end

    test "check! refuses a port type that is not a built-in type, including a typo" do
      [ "acme/thing@1", "aixle/strng@1" ].each do |type|
        data = base.tap { |m| m["ports"]["in"]["x"] = { "type" => type } }
        refusal(data)
      end
    end

    test "all names the broken file; loadable returns the valid blocks and the broken files" do
      Dir.mktmpdir do |dir|
        dir = Pathname(dir)
        FileUtils.cp(BuiltinBlocks::DIR.join("wait-then-continue.json"), dir)
        File.write(dir.join("bad.json"), "{")
        data = base.merge("slug" => "other")
        File.write(dir.join("mismatch.json"), JSON.generate(data))
        File.write(dir.join("copy.json"), JSON.generate(base))

        loaded = BuiltinBlocks.loadable(dir)
        assert_equal [ "aixle/wait-then-continue@1" ], loaded.blocks.map(&:key)
        assert_equal %w[bad.json copy.json mismatch.json], loaded.broken.map(&:file)
              end
    end

    test "all raises naming the broken file" do
      broken = BuiltinBlocks::Loaded.new(blocks: [], broken: [ BuiltinBlocks::Broken.new(file: "bad.json", message: "boom") ])
      BuiltinBlocks.instance_variable_set(:@loadable, broken)
      error = assert_raises(Manifest::Invalid) { BuiltinBlocks.all }
      assert_includes error.message, "bad.json"
    ensure
      BuiltinBlocks.instance_variable_set(:@loadable, nil)
    end

    test "the project registry does not list built-in blocks" do
      assert_empty Registry.new(@project).blocks
    end

    test "a built-in block expands without a module definition row" do
      result = Composite::Expander.new(project: @project, ref: "aixle/wait-then-continue@1", workflow: @target).call
      step = result.steps.sole
      assert_equal [ "wait", { "delay_seconds" => 3600 } ], step.values_at("kind", "kind_config")
      assert_equal "aixle/wait-then-continue@1", step["composite"]["ref"]
      assert_equal 0, ModuleDefinition.where(namespace: "aixle").count
    end

    test "an unknown built-in ref is not found" do
      assert_raises(ActiveRecord::RecordNotFound) { Composite::Expander.new(project: @project, ref: "aixle/nope@1").call }
    end
  end
end
