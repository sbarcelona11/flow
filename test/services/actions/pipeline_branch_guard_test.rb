# frozen_string_literal: true

require "test_helper"

module Actions
  # CheckSkipActivity is the first line; this is the second. A send on a dead branch is started directly, as if the
  # skip check had failed and the skip policy had let it through.
  class PipelineBranchGuardTest < ActiveSupport::TestCase
    include BranchGuardFixture

    Connection = Data.define(:id, :name, :project)

    setup do
      build_branch_guard_run
      @calls = []
      register_probe
    end

    teardown { Connectors::Registry.reset! }

    def register_probe
      connection = Connection.new(id: 7, name: "Probe", project: @project)
      calls = @calls
      operation = Connectors::Operation.new(key: "ping", name: "ping", description: nil, input_schema: {}, output_schema: nil,
                                            base_effect: "write", drifted: false, cost_cents: nil)
      probe = Class.new(Connectors::Transport) do
        transport :branch_guard_probe, target: "branch_guard_probe_operation"

        define_method(:async?) { false }
        define_method(:scope_of) { |c| c.project }
        define_method(:connections) { |project| project == connection.project ? [ connection ] : [] }
        define_method(:connection_for) { |config, project| connections(project).find { |c| c.id == config["probe_id"] } }
        define_method(:operations) { |_connection| [ operation ] }
        define_method(:owner) { |c| c&.name }
        define_method(:label) { |c, op| "#{owner(c)} · #{op.name}" }
        define_method(:call) do |connection:, operation:, arguments:, context:|
          calls << arguments
          Connectors::Result.new(ok: true, structured: { "pong" => true })
        end
      end
      Connectors::Registry.reset!
      Connectors::Registry.stubs(:discovered_transports).returns([ probe ])
    end

    def start(step_run = @send_run)
      Pipeline.start(step_run: step_run, kind_config: SEND_CONFIG, depends_on_step_ids: step_run.step.depends_on_step_ids)
    end

    test "with the check failing, a send on a dead branch is skipped and never sent" do
      result = start

      assert_equal({ "mode" => "done", "outcome" => "skipped" }, result)
      assert_equal [ "skipped", "Branch not taken (Is LinkedIn on)" ], @send_run.reload.values_at(:state, :skip_reason)
      assert_empty @calls
      assert_equal 0, ActionCall.where(step_run: @send_run).count
      assert_nil @send_run.action_attempted_at
    end

    test "a send whose approval sits upstream of the condition never goes out on the dead branch" do
      assert_equal "send", SEND_CONFIG["effect"]
      assert_includes @send.depends_on_step_ids, @gate.id
      assert @run.step_runs.where(step: @gate, state: "completed", decision: "approved").exists?

      assert_equal "skipped", start["outcome"]
      assert_empty @calls
    end

    test "a queued job of a dead-branch step is failed unsent" do
      job = ActionJob.create!(step_run: @send_run, state: "queued", deadline_at: 1.hour.from_now, kind_config: SEND_CONFIG,
                              target_type: "branch_guard_probe_operation", depends_on_step_ids: [ @condition.id ], rate_limit_key: "k")

      Pipeline.submit_queued(job)

      assert_equal "failed", job.reload.state
      assert_equal "skipped", @send_run.reload.state
      assert_empty @calls
    end

    test "a guard that cannot read the database raises and nothing is sent" do
      Workflows::Branches.stubs(:for_run).raises(ActiveRecord::ConnectionNotEstablished)

      assert_raises(ActiveRecord::ConnectionNotEstablished) { start }
      assert_empty @calls
      assert_equal "pending", @send_run.reload.state
    end

    test "a live send goes out" do
      @run.step_runs.where(step: @condition).update_all(branch_verdict: "then")

      assert_equal "completed", start["outcome"]
      assert_equal [ { "q" => "hi" } ], @calls
    end
  end
end
