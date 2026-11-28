# frozen_string_literal: true

require "test_helper"

module Actions
  class PipelinePortBindingsTest < ActiveSupport::TestCase
    Connection = Data.define(:id, :name, :project)
    SCHEMA = { "type" => "object",
               "properties" => { "doc" => { "type" => "object" }, "note" => { "type" => "string" },
                                 "list" => { "type" => "array" } } }.freeze

    setup do
      @company = create(:company)
      @user = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project)
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
      @producer = create(:step, workflow: @workflow, name: "Fetch")
      @calls = []
      register_probe
    end

    teardown { Connectors::Registry.reset! }

    def register_probe(base_effect: "write", &on_call)
      connection = Connection.new(id: 7, name: "Probe", project: @project)
      calls = @calls
      operation = Connectors::Operation.new(key: "ping", name: "ping", description: nil, input_schema: SCHEMA, output_schema: nil,
                                            base_effect: base_effect, drifted: false)
      probe = Class.new(Connectors::Transport) do
        transport :output_inputs_probe, target: "output_inputs_probe_operation"

        define_method(:async?) { false }
        define_method(:scope_of) { |c| c.project }
        define_method(:connections) { |project| project == connection.project ? [ connection ] : [] }
        define_method(:connection_for) { |config, project| connections(project).find { |c| c.id == config["probe_id"] } }
        define_method(:operations) { |_connection| [ operation ] }
        define_method(:owner) { |c| c&.name }
        define_method(:label) { |c, op| "#{owner(c)} · #{op.name}" }
        define_method(:call) do |connection:, operation:, arguments:, context:|
          calls << { arguments: arguments }
          on_call&.call
          Connectors::Result.new(ok: true, structured: { "pong" => true })
        end
      end
      Connectors::Registry.reset!
      Connectors::Registry.stubs(:discovered_transports).returns([ probe ])
    end

    def config(arguments, effect: "write")
      { "target" => "output_inputs_probe_operation", "probe_id" => 7, "arguments" => arguments, "effect" => effect }
    end

    def token(name, step: @producer) = "{{output:#{step.id}:#{name}}}"

    def produce(name, content, step: @producer, state: :completed)
      run = @run.step_runs.where(step: step, state: state).first || create(:step_run, workflow_run: @run, step: step, state: state)
      OutputWriter.write!(step_run: run, name: name, payload: content)
    end

    def new_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))

    def start(step_run, config, depends_on: []) = Pipeline.start(step_run: step_run, kind_config: config, depends_on_step_ids: depends_on)

    def run_with(bindings, arguments, depends_on: [])
      step = create(:step, workflow: @workflow)
      step.update_columns(port_bindings: bindings)
      run = create(:step_run, workflow_run: @run, step: step)
      start(run, config(arguments), depends_on: depends_on)
      run
    end

    test "a whole-argument output port reads the upstream JSON" do
      produce("doc.json", { "id" => 7 })

      run = run_with({ "doc" => { "output" => { "step" => @producer.id, "file" => "doc.json" } } }, { "doc" => "{{port:doc}}" })

      assert_equal [ { "doc" => { "id" => 7 } } ], @calls.pluck(:arguments)
      assert_equal "completed", run.reload.state
    end

    test "a context port resolves from shared_context" do
      @run.update!(shared_context: { "period" => { "week_start" => "2026-11-23" } })

      run_with({ "when" => { "context" => "period.week_start" } }, { "note" => "week of {{port:when}}", "whole" => "{{port:when}}" })

      assert_equal [ { "note" => "week of 2026-11-23", "whole" => "2026-11-23" } ], @calls.pluck(:arguments)
    end

    test "a literal port is its text" do
      run_with({ "x" => { "literal" => "ship it" } }, { "note" => "{{port:x}} now" })

      assert_equal [ { "note" => "ship it now" } ], @calls.pluck(:arguments)
    end

    test "a missing context key fails with the known message" do
      run = run_with({ "when" => { "context" => "period.week_start" } }, { "note" => "{{port:when}}" })

      assert_includes run.reload.error_message, "The run's context has no value for period.week_start."
      assert_empty @calls
    end

    test "an unbound whole-argument port is empty" do
      run_with({}, { "note" => "{{port:nothing}}" })

      assert_equal [ { "note" => "" } ], @calls.pluck(:arguments)
    end

    test "a step without a map keeps its text" do
      run_with(nil, { "note" => "{{port:nothing}}" })

      assert_equal [ { "note" => "{{port:nothing}}" } ], @calls.pluck(:arguments)
    end
  end
end
