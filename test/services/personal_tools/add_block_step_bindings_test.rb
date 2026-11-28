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

    test "a literal is stored as the instance map and the token stays for run time" do
      body = assert_ok(add({ "fetch_invoice_invoice" => "the leadership team" }))

      steps = Step.where(id: body["step_ids"]).order(:position)
      assert_equal "Summarise {{port:fetch_invoice_invoice}}", steps.first.instructions
      assert(steps.all? { |step| step.port_bindings == { "fetch_invoice_invoice" => { "literal" => "the leadership team" } } })
      assert_equal [], body["unbound_ports"]
    end

    test "an output string is stored as an output binding and becomes a dependency" do
      body = assert_ok(add({ "fetch_invoice_invoice" => "{{output:#{@upstream.id}:doc.json}}" }))

      steps = Step.where(id: body["step_ids"]).order(:position)
      assert_equal "Summarise {{port:fetch_invoice_invoice}}", steps.first.instructions
      assert_equal({ "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true },
                   steps.first.port_bindings["fetch_invoice_invoice"])
      assert_equal [ @upstream.id ], steps.first.depends_on_step_ids
    end

    test "an unbound port is reported and renders as its name at run time" do
      body = assert_ok(add({}))

      step = Step.where(id: body["step_ids"]).order(:position).first
      assert_equal({}, step.port_bindings)
      assert_equal "Summarise fetch_invoice_invoice", InstructionReferences::Renderer.new(step: step, project: @project).render(step.instructions)
      assert_equal [ "fetch_invoice_invoice" ], body["unbound_ports"]
    end
  end
end
