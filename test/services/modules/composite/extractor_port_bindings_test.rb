# frozen_string_literal: true

require "test_helper"

module Modules
  module Composite
    class ExtractorPortBindingsTest < ActiveSupport::TestCase
      include CompositeHelper

      setup do
        build_composite_project
        build_pipeline
        @instance = SecureRandom.uuid
        @target = create(:workflow, scope: @project, name: "Target")
        @upstream = create(:step, workflow: @target, name: "Upstream", position: 1, kind: "action",
                                  kind_config: rest_config("read", "output_name" => "doc.json"))
      end

      def stored_step(bindings, **attrs)
        create(:step, workflow: @target, name: "Draft", position: 2, instructions: "Summarise {{port:doc}}",
                      composite: { "ref" => "local/invoice-flow@1", "instance" => @instance, "node" => "summarise" },
                      port_bindings: bindings, output_asset_specs: [ { "name" => "summary.md" } ], **attrs)
      end

      def extract(step) = Extractor.new(workflow: @target, step_ids: [ step.id ], label: "Again").manifest

      test "a stored instance is extracted with its ports materialised" do
        step = stored_step({ "doc" => { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true } })

        manifest = extract(step).manifest
        graph = manifest["graph"]["steps"].first

        assert_equal 1, manifest["ports"]["in"].size
        port = manifest["ports"]["in"].keys.first
        assert_equal "Summarise {{port:#{port}}}", graph["instructions"]
      end

      test "a literal port is extracted as its text and an unbound one as its name" do
        literal = extract(stored_step({ "doc" => { "literal" => "the annual report" } })).manifest
        assert_equal "Summarise the annual report", literal["graph"]["steps"].first["instructions"]
        assert_empty literal["ports"]["in"]
      end

      test "a context-bound port can't be extracted" do
        step = stored_step({ "doc" => { "context" => "period.week_start" } })

        error = assert_raises(Extractor::Invalid) { extract(step) }
        assert_equal "Draft reads period.week_start from the start of the run; disconnect it before saving as a block.", error.message
      end
    end
  end
end
