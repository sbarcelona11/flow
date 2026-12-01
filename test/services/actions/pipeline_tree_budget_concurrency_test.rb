# frozen_string_literal: true

require "test_helper"

module Actions
  # Committed data and real connections: the tree lock is a Postgres advisory lock, which only separate transactions on
  # separate connections contend for.
  class PipelineTreeBudgetConcurrencyTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    Connection = Data.define(:id, :name, :project)

    test "two children racing for the root's last budget cannot both pass" do
      build_tree
      register_probe(cost_cents: 60)
      gate = Queue.new
      threads = @step_runs.map do |step_run|
        Thread.new do
          gate.pop
          ActiveRecord::Base.connection_pool.with_connection do
            Pipeline.start(step_run: StepRun.find(step_run.id), kind_config: config, depends_on_step_ids: [])
          end
        end
      end
      2.times { gate << true }
      threads.each { |thread| thread.join rescue nil }

      assert_equal [ "completed", "failed" ], @step_runs.map { |step_run| step_run.reload.state }.sort
      assert_equal 1, StepRun.where(id: @step_runs.map(&:id), error_category: "budget_exceeded").count
      assert_equal 60, ActionCall.where(step_run_id: @step_runs.map(&:id)).sum(:estimated_cost_cents)
    end

    teardown do
      Connectors::Registry.reset!
      cleanup
    end

    private

    def build_tree
      @company = create(:company)
      user = create(:user, company: @company)
      @owner = user
      @project = create(:project, company: @company, owner: user)
      @workflow = create(:workflow, scope: @project)
      @root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: user, budget_cents: 100)
      node = create(:step_run, workflow_run: @root, step: create(:step, workflow: @workflow))
      @children = create_list(:workflow_run, 2, :running, project: @project, workflow: @workflow, user: user, source: "parent_step",
                                                           parent_step_run: node, root_run: @root)
      @step_runs = @children.map { |child| create(:step_run, workflow_run: child, step: create(:step, workflow: @workflow)) }
      @node = node
    end

    def config = { "target" => "pipeline_tree_probe_operation", "probe_id" => 7, "arguments" => { "q" => "hi" }, "effect" => "write" }

    # `uses_action_jobs?` is asked after the budget check, while the lock is still held: the sleep is the rest of the
    # attempt, which widens the window a missing lock would leave open.
    def register_probe(cost_cents:)
      connection = Connection.new(id: 7, name: "Probe", project: @project)
      operation = Connectors::Operation.new(key: "ping", name: "ping", description: nil, input_schema: {}, output_schema: nil,
                                            base_effect: "write", drifted: false, cost_cents: cost_cents)
      probe = Class.new(Connectors::Transport) do
        transport :pipeline_tree_concurrency_probe, target: "pipeline_tree_probe_operation"

        define_method(:async?) { false }
        define_method(:uses_action_jobs?) do
          sleep 0.3
          false
        end
        define_method(:scope_of) { |c| c.project }
        define_method(:connections) { |project| project == connection.project ? [ connection ] : [] }
        define_method(:connection_for) { |config, project| connections(project).find { |c| c.id == config["probe_id"] } }
        define_method(:operations) { |_connection| [ operation ] }
        define_method(:owner) { |c| c&.name }
        define_method(:label) { |c, op| "#{owner(c)} · #{op.name}" }
        define_method(:call) { |connection:, operation:, arguments:, context:| Connectors::Result.new(ok: true, structured: { "pong" => true }) }
      end
      Connectors::Registry.reset!
      Connectors::Registry.stubs(:discovered_transports).returns([ probe ])
    end

    def cleanup
      if @root
        run_ids = [ @root.id, *Array(@children).map(&:id) ]
        step_run_ids = StepRun.where(workflow_run_id: run_ids).ids
        ActionCall.where(step_run_id: step_run_ids).delete_all
        WorkflowRun.where(id: run_ids).update_all(parent_step_run_id: nil)
        StepRun.where(id: step_run_ids).delete_all
        WorkflowRun.where(id: run_ids).delete_all
      end
      @workflow&.steps&.delete_all
      @workflow&.delete
      @project&.delete
      return unless @company

      CompanyMembership.where(company_id: @company.id).delete_all
      if @owner
        UserIdentity.where(user_id: @owner.id).delete_all
        UserSession.where(user_id: @owner.id).delete_all
        @owner.delete
      end
      CompanyAuthPolicy.where(company_id: @company.id).delete_all
      IdentityProvider.where(company_id: @company.id).delete_all
      @company.delete
    end
  end
end
