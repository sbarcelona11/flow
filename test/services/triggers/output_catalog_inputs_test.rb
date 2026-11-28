# frozen_string_literal: true

require "test_helper"

class Triggers::OutputCatalogInputsTest < ActiveSupport::TestCase
  include CompositeHelper

  INPUTS = [ { "name" => "since", "label" => "Since", "type" => "aixle/date@1", "required" => true },
             { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => false } ].freeze

  setup do
    build_composite_project
    @workflow = create(:workflow, scope: @project, name: "Inputs", config: { "inputs" => INPUTS })
    stamp_composite({ "kind" => "block", "namespace" => "local", "slug" => "consume-date", "version" => 1, "label" => "c", "executor" => "composite",
                      "ports" => { "in" => { "doc" => { "type" => "aixle/date@1" } }, "out" => {} },
                      "graph" => { "steps" => [ { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Use {{port:doc}}" } ] } })
  end

  test "inputs are start outputs from manual runs" do
    assert_includes Triggers::OutputCatalog.for_workflow(@workflow),
                    Triggers::OutputCatalog::Output.new(key: "input.since", type: "aixle/date@1", label: "Since", triggers: [ "manual" ])
    assert_includes Triggers::OutputCatalog.keys_for(@workflow), "input.region"
    assert_equal "aixle/string@1", Triggers::OutputCatalog.check_options(@workflow)[:context_types]["input.region"]
  end

  test "an explicit config overrides the stored one" do
    options = Triggers::OutputCatalog.check_options(@workflow, config: {})

    assert_not_includes options[:context_keys], "input.since"
  end

  test "a binding to an input is provided and typed" do
    step = Modules::BlockInsertion.call(project: @project, workflow: @workflow, ref: "local/consume-date@1", bindings: { "doc" => "x" }, stored: true).steps.first
    @workflow.steps.where(composite: step.composite).update_all(port_bindings: { "doc" => { "context" => "input.since" } })
    issues = DataFlow::Check.for_workflow(@workflow.reload, project: @project, **Triggers::OutputCatalog.check_options(@workflow)).issues

    assert_empty issues.select { |issue| issue.code == "context_unavailable" }
    assert_empty issues.select { |issue| issue.code == "type_mismatch" }

    @workflow.steps.where(composite: step.composite).update_all(port_bindings: { "doc" => { "context" => "input.region" } })
    issues = DataFlow::Check.for_workflow(@workflow.reload, project: @project, **Triggers::OutputCatalog.check_options(@workflow)).issues

    assert_equal [ "type_mismatch" ], issues.map(&:code).uniq - [ "input_optional_empty" ]
  end
end
