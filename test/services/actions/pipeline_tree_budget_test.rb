# frozen_string_literal: true

require "test_helper"

module Actions
  class PipelineTreeBudgetTest < ActiveSupport::TestCase
    Connection = Data.define(:id, :name, :project)

    setup do
      @company = create(:company)
      @user = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project)
      @root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, budget_cents: 100)
      @node = create(:step_run, workflow_run: @root, step: create(:step, workflow: @workflow))
      @children = create_list(:workflow_run, 2, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step",
                                                           parent_step_run: @node, root_run: @root)
      @calls = []
      register_probe(cost_cents: 60)
    end

    teardown { Connectors::Registry.reset! }

    def register_probe(cost_cents:)
      connection = Connection.new(id: 7, name: "Probe", project: @project)
      calls = @calls
      operation = Connectors::Operation.new(key: "ping", name: "ping", description: nil, input_schema: {}, output_schema: nil,
                                            base_effect: "write", drifted: false, cost_cents: cost_cents)
      probe = Class.new(Connectors::Transport) do
        transport :pipeline_tree_probe, target: "pipeline_tree_probe_operation"

        define_method(:async?) { false }
        define_method(:scope_of) { |c| c.project }
        define_method(:connections) { |project| project == connection.project ? [ connection ] : [] }
        define_method(:connection_for) { |config, project| connections(project).find { |c| c.id == config["probe_id"] } }
        define_method(:operations) { |_connection| [ operation ] }
        define_method(:owner) { |c| c&.name }
        define_method(:label) { |c, op| "#{owner(c)} · #{op.name}" }
        define_method(:call) do |connection:, operation:, arguments:, context:|
          calls << context
          Connectors::Result.new(ok: true, structured: { "pong" => true })
        end
      end
      Connectors::Registry.reset!
      Connectors::Registry.stubs(:discovered_transports).returns([ probe ])
    end

    def config = { "target" => "pipeline_tree_probe_operation", "probe_id" => 7, "arguments" => { "q" => "hi" }, "effect" => "write" }

    def child_step_run(child) = create(:step_run, workflow_run: child, step: create(:step, workflow: @workflow))

    def start(step_run) = Pipeline.start(step_run: step_run, kind_config: config, depends_on_step_ids: [])

    test "actions of two children are serialized on the root cap: the first records, the second is refused" do
      first = child_step_run(@children[0])
      second = child_step_run(@children[1])

      start(first)
      start(second)

      assert_equal [ "completed", "failed" ], [ first.reload.state, second.reload.state ]
      assert_equal 1, StepRun.where(error_category: "budget_exceeded").count
      assert_equal 1, @calls.size
      assert_includes second.error_message, "the run tree has $0.40 left of its $1.00 cap"
    end

    test "a refusal at the root's cap fails the child run and the root run" do
      start(child_step_run(@children[0]))
      start(child_step_run(@children[1]))

      assert_equal "budget_exceeded", @children[1].reload.failure_reason
      assert_equal "budget_exceeded", @root.reload.failure_reason
    end

    test "every run of a tree takes the one lock, keyed by the root run" do
      keys = []
      record = ->(*, payload) { keys << payload[:sql].to_s[/pg_advisory_xact_lock\((\d+), (\d+)\)/, 2] if payload[:sql].to_s.include?("pg_advisory_xact_lock") }

      ActiveSupport::Notifications.subscribed(record, "sql.active_record") do
        start(child_step_run(@children[0]))
        start(child_step_run(@children[1]))
      end

      assert_equal [ @root.id.to_s ] * 2, keys
    end

    test "a tree whose root has no cap takes no lock" do
      @root.update_columns(budget_cents: nil)
      statements = []
      record = ->(*, payload) { statements << payload[:sql].to_s if payload[:sql].to_s.include?("pg_advisory_xact_lock") }

      ActiveSupport::Notifications.subscribed(record, "sql.active_record") { start(child_step_run(@children[0])) }

      assert_empty statements
    end

    test "an action of a grandchild is held to a capped child under an uncapped root, and marks the runs up to it" do
      @root.update_columns(budget_cents: nil)
      @children[0].update_columns(budget_cents: 100)
      grandchild = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step",
                                                   parent_step_run: child_step_run(@children[0]), root_run: @root)
      start(child_step_run(@children[0]))
      refused = child_step_run(grandchild)

      start(refused)

      assert_equal "budget_exceeded", refused.reload.error_category
      assert_equal [ "budget_exceeded", "budget_exceeded", nil ], [ grandchild, @children[0], @root ].map { |run| run.reload.failure_reason }
    end
  end
end
