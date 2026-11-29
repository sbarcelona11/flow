# frozen_string_literal: true

require "test_helper"

# The Connect-inputs dialog posts camelCase JSON to expand, and the builder then saves the expanded steps
# with the producer still a draft step. The binding must end up naming the producer's real id.
class Api::V1::Projects::BlocksExpandCamelCaseTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  setup do
    build_composite_project
    build_pipeline
    stamp_composite(Modules::Composite::Extractor.new(workflow: @workflow, step_ids: [ @summarise.id, @approve.id, @send.id ],
                                                      label: "Invoice flow").manifest.manifest)
    @target = create(:workflow, scope: @project, name: "Target")
    sign_in_as(@user)
  end

  test "a binding to an unsaved step is stored by the expand request and rewritten to the real id on save" do
    post expand_api_v1_project_blocks_path(@project), as: :json, params: {
      ref: "local/invoice-flow@1", storeBindings: true, workflowId: @target.id, firstIndex: 3,
      bindings: { fetch_invoice_invoice: { output: { step: "new-2", file: "doc.json" } } }
    }

    assert_response :success
    expanded = response.parsed_body["steps"]
    assert_equal({ "output" => { "step" => "new-2", "file" => "doc.json" }, "creates_dependency" => true },
                 expanded.first["port_bindings"]["fetch_invoice_invoice"])
    assert_includes expanded.first["depends_on_step_ids"], "new-2"

    producer = { key: "new-2", name: "Producer", kind: "agent", outputAssetSpecs: [ { name: "doc.json" } ] }
    saved = expanded.each_with_index.map do |step, i|
      { key: "new-#{i + 3}", name: step["name"], instructions: step["instructions"], kind: step["kind"], kindConfig: step["kind_config"],
        dependsOnStepIds: step["depends_on_step_ids"], portBindings: step["port_bindings"],
        composite: step["composite"], outputAssetSpecs: step["output_asset_specs"], budgetCents: step["budget_cents"] }
    end
    put api_v1_project_workflow_aggregate_path(@project, @target),
        params: { baseVersion: @target.reload.current_version_number, aggregate: { name: "Target", steps: [ producer, *saved ] } }, as: :json

    assert_response :success, response.body
    real = @target.steps.not_deleted.find_by!(name: "Producer")
    binding = @target.steps.not_deleted.find_by!(name: expanded.first["name"]).port_bindings
    assert_equal [ real.id, "doc.json" ], binding.dig("fetch_invoice_invoice", "output").values_at("step", "file")
    assert_includes @target.steps.not_deleted.find_by!(name: expanded.first["name"]).depends_on_step_ids, real.id
  end
end
