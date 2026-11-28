# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::BlocksExpandStoredTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  setup do
    build_composite_project
    build_pipeline
    stamp_composite(Modules::Composite::Extractor.new(workflow: @workflow, step_ids: [ @summarise.id, @approve.id, @send.id ],
                                                      label: "Invoice flow").manifest.manifest)
    @target = create(:workflow, scope: @project, name: "Target")
    @upstream = create(:step, workflow: @target, name: "Upstream", position: 1, kind: "action",
                              kind_config: rest_config("read", "output_name" => "doc.json"))
    sign_in_as(@user)
  end

  def expand(**params)
    post expand_api_v1_project_blocks_path(@project), params: { ref: "local/invoice-flow@1", **params }, as: :json
  end

  test "store_bindings returns port_bindings and leaves tokens" do
    expand(bindings: { fetch_invoice_invoice: "{{output:#{@upstream.id}:doc.json}}" }, store_bindings: true, workflow_id: @target.id)

    assert_response :success
    first = response.parsed_body["steps"].first
    assert_equal "Summarise {{port:fetch_invoice_invoice}}", first["instructions"]
    assert_equal({ "fetch_invoice_invoice" => { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true } },
                 first["port_bindings"])
    assert_equal [ @upstream.id ], first["depends_on_step_ids"]
  end

  test "store_bindings without a workflow_id is a 422" do
    expand(bindings: { fetch_invoice_invoice: "plain" }, store_bindings: true)

    assert_response :unprocessable_entity
    assert_match(/workflow_id/, response.parsed_body["error"])
  end

  test "a context source is accepted and an invalid one is a 422" do
    expand(bindings: { fetch_invoice_invoice: { context: "period.week_start" } }, store_bindings: true, workflow_id: @target.id)
    assert_response :success
    assert_equal({ "context" => "period.week_start" }, response.parsed_body["steps"].first.dig("port_bindings", "fetch_invoice_invoice"))

    expand(bindings: { fetch_invoice_invoice: { literal: "{{x}}" } }, store_bindings: true, workflow_id: @target.id)
    assert_response :unprocessable_entity
  end

  test "without store_bindings nothing is stored" do
    expand(bindings: { fetch_invoice_invoice: "plain" })

    assert_response :success
    assert_equal "Summarise plain", response.parsed_body["steps"].first["instructions"]
    assert_not response.parsed_body["steps"].first.key?("port_bindings")
  end
end
