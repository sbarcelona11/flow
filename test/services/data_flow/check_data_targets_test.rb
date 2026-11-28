# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckDataTargetsTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    build_composite_project
    @target = create(:workflow, scope: @project, name: "Target")
    stamp_composite(consumer_manifest("consume-record", "aixle/record@1"))
    stamp_composite(consumer_manifest("consume-date", "aixle/date@1"))
    @transform = create(:step, workflow: @target, name: "Shape", kind: "action", agent: nil, position: 1,
                               kind_config: { "target" => "transform", "expression" => "@", "arguments" => {} })
  end

  def consumer_manifest(slug, type)
    { "kind" => "block", "namespace" => "local", "slug" => slug, "version" => 1, "label" => slug, "executor" => "composite",
      "ports" => { "in" => { "doc" => { "type" => type } }, "out" => {} },
      "graph" => { "steps" => [ { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Use {{port:doc}}",
                                  "depends_on" => [ "port:doc" ] } ] } }
  end

  def mismatches(ref)
    bindings = { "doc" => { "output" => { "step" => @transform.id, "file" => "result.json" } } }
    Modules::BlockInsertion.call(project: @project, workflow: @target, ref: ref, bindings: bindings, stored: true)
    DataFlow::Check.for_workflow(@target.reload, project: @project).issues.select { |issue| issue.code == "type_mismatch" }
  end

  test "a transform's json result feeds a record port and not a date port" do
    assert_empty mismatches("local/consume-record@1")
    assert_equal 1, mismatches("local/consume-date@1").size
  end
end
