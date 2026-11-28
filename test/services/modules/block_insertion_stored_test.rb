# frozen_string_literal: true

require "test_helper"

module Modules
  class BlockInsertionStoredTest < ActiveSupport::TestCase
    include CompositeHelper

    setup do
      build_composite_project
      build_pipeline
      stamp_composite(Composite::Extractor.new(workflow: @workflow, step_ids: [ @summarise.id, @approve.id, @send.id ], label: "Invoice flow").manifest.manifest)
      @target = create(:workflow, scope: @project, name: "Target")
      @upstream = create(:step, workflow: @target, name: "Upstream", position: 1, kind: "action", kind_config: rest_config("read", "output_name" => "doc.json"))
    end

    def insert(bindings, stored: true) = BlockInsertion.call(project: @project, workflow: @target, ref: "local/invoice-flow@1", bindings: bindings, stored: stored)

    test "stored insertion saves the same map on every step and keeps the token" do
      result = insert({ "fetch_invoice_invoice" => "{{output:#{@upstream.id}:doc.json}}" })

      expected = { "fetch_invoice_invoice" => { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true } }
      assert_equal 3, result.steps.size
      assert(result.steps.all? { |step| step.reload.port_bindings == expected })
      assert_equal "Summarise {{port:fetch_invoice_invoice}}", result.steps.first.instructions
      assert_equal [ @upstream.id ], result.steps.first.depends_on_step_ids
    end

    test "a binding that names a step the instance itself creates is refused, even when the id is guessed" do
      guess = Step.maximum(:id) + 1

      assert_raises(ActiveRecord::RecordInvalid, BlockInsertion::Refused) do
        insert({ "fetch_invoice_invoice" => { "output" => { "step" => guess, "file" => "doc.json" } } })
      end
      assert_equal 1, @target.steps.count
    end

    test "a draft step key is refused" do
      assert_raises(BlockInsertion::Refused) { insert({ "fetch_invoice_invoice" => { "output" => { "step" => "new-9", "file" => "doc.json" } } }) }
    end

    test "the default mode stores no map" do
      result = insert({ "fetch_invoice_invoice" => "plain" }, stored: false)

      assert_equal "Summarise plain", result.steps.first.instructions
      assert(result.steps.all? { |step| step.reload.port_bindings.nil? })
    end
  end
end
