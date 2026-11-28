# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class AddBlockStepBindingsTest < ActiveSupport::TestCase
    include CompositeHelper

    setup do
      build_authoring_world
      @connector = create(:api_connector, scope: @project, name: "billing")
      @operation = create(:api_operation, api_connector: @connector, name: "get_invoice")
      @workflow = create(:workflow, scope: @project, name: "Invoices")
      build_pipeline
      stamp_composite(Modules::Composite::Extractor.new(workflow: @workflow, step_ids: [ @summarise.id, @approve.id, @send.id ], label: "Invoice flow").manifest.manifest)
      @target = create(:workflow, scope: @project, name: "Target").tap { |workflow| Versions.ensure_baseline!(workflow) }
      @upstream = create(:step, workflow: @target, name: "Upstream", position: 1, kind: "action", kind_config: rest_config("read", "output_name" => "doc.json"))
    end

    def add(bindings)
      run_tool(AddBlockStep, { workflow_id: @target.id, ref: "local/invoice-flow@1", bindings: bindings, base_version: @target.reload.current_version_number })
    end

    test "a literal is substituted into the text and no unresolved port token or map is stored" do
      body = assert_ok(add({ "fetch_invoice_invoice" => "the leadership team" }))

      steps = Step.where(id: body["step_ids"]).order(:position)
      assert_equal "Summarise the leadership team", steps.first.instructions
      assert(steps.all? { |step| step.port_bindings.nil? })
      assert_equal [], body["unbound_ports"]
    end

    test "an output string is substituted and becomes a dependency" do
      body = assert_ok(add({ "fetch_invoice_invoice" => "{{output:#{@upstream.id}:doc.json}}" }))

      steps = Step.where(id: body["step_ids"]).order(:position)
      assert_equal "Summarise {{output:#{@upstream.id}:doc.json}}", steps.first.instructions
      assert_equal [ @upstream.id ], steps.first.depends_on_step_ids
    end

    test "an unbound port leaves no port token for an agent to read raw" do
      body = assert_ok(add({}))

      assert(Step.where(id: body["step_ids"]).none? { |step| step.instructions.to_s.include?("{{port:") })
      assert_equal [ "fetch_invoice_invoice" ], body["unbound_ports"]
    end
  end
end
