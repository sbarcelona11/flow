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

    test "check! refuses a built-in block that names project resources or holds an action" do
      base = BuiltinBlocks.find("aixle/wait-then-continue@1").to_h.deep_dup
      [ { "agent_id" => 1 }, { "tool_ids" => [ 1 ] }, { "skills" => [ "writer" ] } ].each do |extra|
        data = base.deep_dup.tap { |m| m["graph"]["steps"][0].merge!(extra) }
        assert_raises(Manifest::Invalid) { BuiltinBlocks.check!(Manifest.from_hash(data)) }
      end
    end

    test "check! refuses an action step and a port type outside aixle" do
      base = BuiltinBlocks.find("aixle/wait-then-continue@1").to_h.deep_dup
      action = base.deep_dup.tap { |m| m["graph"]["steps"][0].merge!("kind" => "action", "kind_config" => rest_config("read")) }
      assert_raises(Manifest::Invalid) { BuiltinBlocks.check!(Manifest.from_hash(action)) }

      typed = base.deep_dup.tap { |m| m["ports"]["in"]["x"] = { "type" => "acme/thing@1" } }
      assert_raises(Manifest::Invalid) { BuiltinBlocks.check!(Manifest.from_hash(typed)) }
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
