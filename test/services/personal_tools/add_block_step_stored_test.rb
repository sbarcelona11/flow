# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class AddBlockStepStoredTest < ActiveSupport::TestCase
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

    test "a whole output string is stored as an output source and the text keeps its token" do
      body = assert_ok(add({ "fetch_invoice_invoice" => "{{output:#{@upstream.id}:doc.json}}" }))

      steps = Step.where(id: body["step_ids"]).order(:position)
      expected = { "fetch_invoice_invoice" => { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true } }
      assert(steps.all? { |step| step.port_bindings == expected })
      assert_equal "Summarise {{port:fetch_invoice_invoice}}", steps.first.instructions
      assert_equal [ @upstream.id ], steps.first.depends_on_step_ids
      assert_equal [], body["unbound_ports"]
    end

    test "a context string and a plain string are stored as context and literal sources" do
      body = assert_ok(add({ "fetch_invoice_invoice" => "{{context:period.week_start}}" }))
      assert_equal({ "context" => "period.week_start" }, Step.find(body["step_ids"].first).port_bindings["fetch_invoice_invoice"])

      body = assert_ok(add({ "fetch_invoice_invoice" => "the leadership team" }))
      assert_equal({ "literal" => "the leadership team" }, Step.find(body["step_ids"].first).port_bindings["fetch_invoice_invoice"])
    end

    test "nothing bound stores an empty map" do
      body = assert_ok(add({}))

      assert(Step.where(id: body["step_ids"]).all? { |step| step.port_bindings == {} })
      assert_equal [ "fetch_invoice_invoice" ], body["unbound_ports"]
    end

    test "an output of a step that is not in the workflow is refused and adds nothing" do
      foreign = create(:step, workflow: @workflow, name: "Foreign", position: 9)
      before = @target.steps.count

      result = add({ "fetch_invoice_invoice" => "{{output:#{foreign.id}:doc.json}}" })

      assert_refused(result, /not in this workflow/)
      assert_equal before, @target.steps.count
    end
  end
end
