# frozen_string_literal: true

require "test_helper"

module Modules
  module Composite
    class ExpanderStoredTest < ActiveSupport::TestCase
      include CompositeHelper

      setup do
        build_composite_project
        build_pipeline
        @manifest = Extractor.new(workflow: @workflow, step_ids: [ @summarise.id, @approve.id, @send.id ], label: "Invoice flow").manifest.manifest
        @definition = stamp_composite(@manifest)
        @target = create(:workflow, scope: @project, name: "Target")
        @upstream = create(:step, workflow: @target, name: "Upstream", position: 1, kind: "action",
                                  kind_config: rest_config("read", "output_name" => "doc.json"))
      end

      def expand(bindings: { "fetch_invoice_invoice" => "{{output:#{@upstream.id}:doc.json}}" }, ref: "local/invoice-flow@1", **options)
        Expander.new(project: @project, ref: ref, bindings: bindings, stored: true, **options).call
      end

      test "stored mode keeps the token and stores the same map on every step" do
        result = expand

        assert_equal "Summarise {{port:fetch_invoice_invoice}}", result.steps.first["instructions"]
        expected = { "fetch_invoice_invoice" => { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true } }
        assert(result.steps.all? { |step| step["port_bindings"] == expected })
        assert_includes result.steps.first["depends_on_step_ids"], @upstream.id
        assert_not_same result.steps.first["port_bindings"], result.steps.last["port_bindings"]
      end

      test "stored mode with nothing bound stores an empty map and an unbound port stays unbound" do
        result = expand(bindings: {})

        assert(result.steps.all? { |step| step["port_bindings"] == {} })
        assert_equal "Summarise {{port:fetch_invoice_invoice}}", result.steps.first["instructions"]
        assert_equal [], result.steps.first["depends_on_step_ids"]
        assert_equal [ "fetch_invoice_invoice" ], result.unbound
      end

      test "stored mode keeps a whole-argument token in an action step" do
        @approve.update!(depends_on_step_ids: [ @summarise.id ])
        @send.update!(kind_config: @send.kind_config.merge("arguments" => { "body" => "{{output:#{@summarise.id}:summary.md}}" }))
        stamp_composite(Extractor.new(workflow: @workflow, step_ids: [ @approve.id, @send.id ], label: "Send flow").manifest.manifest)
        port = (Registry.new(@project).block("local/send-flow@1").manifest.ports["in"].keys - [ "summarise" ]).sole
        output = { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => true }

        result = expand(ref: "local/send-flow@1", bindings: { "summarise" => output, port => { "literal" => "hello" } })

        assert_equal "{{port:#{port}}}", result.steps.last.dig("kind_config", "arguments", "body")
        assert_equal({ "summarise" => output, port => { "literal" => "hello" } }, result.steps.last["port_bindings"])
      end

      test "stored mode accepts literal and context sources and refuses a literal that holds a token" do
        result = expand(bindings: { "fetch_invoice_invoice" => { "context" => "period.week_start" } })
        assert_equal({ "context" => "period.week_start" }, result.steps.first.dig("port_bindings", "fetch_invoice_invoice"))
        assert_equal [], result.steps.first["depends_on_step_ids"]

        assert_raises(Expander::Refused) { expand(bindings: { "fetch_invoice_invoice" => { "literal" => "{{config_item:1}}" } }) }
        assert_raises(Expander::Refused) { expand(bindings: { "fetch_invoice_invoice" => { "literal" => "x" * 5000 } }) }
      end

      test "stored mode turns plain strings into sources" do
        literal = expand(bindings: { "fetch_invoice_invoice" => "the leadership team" })
        assert_equal({ "literal" => "the leadership team" }, literal.steps.first.dig("port_bindings", "fetch_invoice_invoice"))

        context = expand(bindings: { "fetch_invoice_invoice" => "{{context:period.week_start}}" })
        assert_equal({ "context" => "period.week_start" }, context.steps.first.dig("port_bindings", "fetch_invoice_invoice"))

        assert_raises(Expander::Refused) { expand(bindings: { "fetch_invoice_invoice" => "see {{output:#{@upstream.id}:doc.json}}" }) }
      end

      test "stored mode refuses an unknown port and an output that names one of the block's own steps" do
        assert_raises(Expander::Refused) { expand(bindings: { "nope" => "x" }) }
        assert_raises(Expander::Refused) do
          expand(bindings: { "fetch_invoice_invoice" => { "output" => { "step" => "new-1", "file" => "doc.json" } } })
        end
      end

      test "stored mode lets the builder name another draft step" do
        result = expand(bindings: { "fetch_invoice_invoice" => { "output" => { "step" => "new-9", "file" => "doc.json" } } }, first_index: 1)

        assert_includes result.steps.first["depends_on_step_ids"], "new-9"
      end

      test "stored mode adds the dependency of a port that a step waits on" do
        @summarise.update!(instructions: "Summarise it")
        stamp_composite(Extractor.new(workflow: @workflow, step_ids: [ @summarise.id, @approve.id, @send.id ], label: "Waiting").manifest.manifest)

        result = expand(ref: "local/waiting@1", bindings: { "fetch_invoice" => { "output" => { "step" => @upstream.id, "file" => "doc.json" } } })
        assert_equal [ @upstream.id ], result.steps.first["depends_on_step_ids"]

        assert_raises(Expander::Refused) { expand(ref: "local/waiting@1", bindings: {}) }
      end

      test "stored mode anchors a dependency on a revising approval of the producer's instance" do
        instance = SecureRandom.uuid
        write = create(:step, workflow: @target, name: "Write", position: 2, instructions: "Write",
                              output_asset_specs: [ { "name" => "status-report.md" } ],
                              composite: { "ref" => "aixle/weekly-status-report@1", "instance" => instance, "node" => "write" })
        approval = create(:step, workflow: @target, name: "Review", position: 3, kind: "approval", depends_on_step_ids: [ write.id ],
                                 kind_config: { "max_revisions" => 3 },
                                 composite: { "ref" => "aixle/weekly-status-report@1", "instance" => instance, "node" => "review" })

        result = expand(ref: "aixle/weekly-status-report@1", workflow: @target,
                        bindings: { "updates" => { "output" => { "step" => write.id, "file" => "status-report.md" } } })

        assert_equal [ approval.id ], result.steps.first["depends_on_step_ids"]
        assert_equal write.id, result.steps.first.dig("port_bindings", "updates", "output", "step")
      end

      test "an explicit creates_dependency false adds no dependency and is kept" do
        bound = { "output" => { "step" => @upstream.id, "file" => "doc.json" }, "creates_dependency" => false }
        result = expand(bindings: { "fetch_invoice_invoice" => bound })

        assert_equal [], result.steps.first["depends_on_step_ids"]
        assert_equal bound, result.steps.first.dig("port_bindings", "fetch_invoice_invoice")
      end

      test "a numeric string step is stored as an integer" do
        result = expand(bindings: { "fetch_invoice_invoice" => { "output" => { "step" => @upstream.id.to_s, "file" => "doc.json" } } })

        assert_equal @upstream.id, result.steps.first.dig("port_bindings", "fetch_invoice_invoice", "output", "step")
      end

      test "the default mode still substitutes and stores nothing" do
        result = Expander.new(project: @project, ref: "local/invoice-flow@1", bindings: { "fetch_invoice_invoice" => "plain" }).call

        assert_equal "Summarise plain", result.steps.first["instructions"]
        assert_not result.steps.first.key?("port_bindings")
      end
    end
  end
end
