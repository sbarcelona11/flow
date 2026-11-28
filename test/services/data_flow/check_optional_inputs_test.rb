# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckOptionalInputsTest < ActiveSupport::TestCase
  INPUTS = [ { "name" => "note", "label" => "Note", "type" => "aixle/string@1", "required" => false },
             { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true },
             { "name" => "lang", "label" => "Language", "type" => "aixle/string@1", "required" => false, "default" => "en" } ].freeze

  setup do
    @project = create(:project, :standalone)
    @workflow = create(:workflow, scope: @project, config: { "inputs" => INPUTS })
  end

  def warnings_for(instructions)
    create(:step, workflow: @workflow, position: 1, instructions: instructions)
    DataFlow::Check.for_workflow(@workflow.reload, project: @project, **Triggers::OutputCatalog.check_options(@workflow)).warnings
                   .select { |issue| issue.code == "input_optional_empty" }
  end

  test "reading an optional input that has no default warns" do
    found = warnings_for("Note: {{context:input.note}}")

    assert_equal 1, found.size
    assert_includes found.first.message, "input.note is optional and may be empty: give it a default or make it required"
  end

  test "a required input and an optional one with a default do not warn" do
    assert_empty warnings_for("Region {{context:input.region}} in {{context:input.lang}}")
  end

  test "a port binding to an optional input without a default warns" do
    create(:step, workflow: @workflow, position: 1, instructions: "Use {{port:doc}}", port_bindings: { "doc" => { "context" => "input.note" } })
    check = DataFlow::Check.for_workflow(@workflow.reload, project: @project, **Triggers::OutputCatalog.check_options(@workflow))
    found = check.warnings.select { |issue| issue.code == "input_optional_empty" }

    assert_equal [ "bindings.doc" ], found.map(&:field)
  end
end
