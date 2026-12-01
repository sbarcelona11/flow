# frozen_string_literal: true

module Budgets
  # What a step and its run have spent, and whether that reached a cap.
  #
  # Spend is the usage cost of the sessions of the step runs plus the estimates
  # their action calls recorded. A session shared by several step runs counts in
  # full toward each step that used it (conservative), and once in the run total.
  class Ledger
    def self.spend_by_step(workflow_run)
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { run_id: workflow_run.id } ])
        WITH sessions AS (
          SELECT DISTINCT step_id, terminal_session_id FROM step_runs
          WHERE workflow_run_id = :run_id AND terminal_session_id IS NOT NULL),
        usage AS (
          SELECT sessions.step_id, SUM(usage_statistics.cost_cents) AS cents
          FROM sessions JOIN usage_statistics ON usage_statistics.terminal_session_id = sessions.terminal_session_id
          GROUP BY sessions.step_id),
        estimates AS (
          SELECT step_runs.step_id, SUM(action_calls.estimated_cost_cents) AS cents
          FROM action_calls JOIN step_runs ON step_runs.id = action_calls.step_run_id
          WHERE step_runs.workflow_run_id = :run_id GROUP BY step_runs.step_id)
        SELECT COALESCE(usage.step_id, estimates.step_id) AS step_id,
               (COALESCE(usage.cents, 0) + COALESCE(estimates.cents, 0))::bigint AS cents
        FROM usage FULL JOIN estimates ON estimates.step_id = usage.step_id
      SQL
      ApplicationRecord.connection.select_rows(sql).to_h { |step_id, cents| [ step_id.to_i, cents.to_i ] }
    end

    # What a run has spent, for a caller that has only its id.
    def self.run_spent_cents(workflow_run_id)
      new(StepRun.new(workflow_run_id: workflow_run_id)).run_spent_cents
    end

    # Whether any cap above or on this run has been reached by it and what it started.
    def self.run_cap_reached?(workflow_run_id)
      new(StepRun.new(workflow_run_id: workflow_run_id)).run_verdict.present?
    end

    def initialize(step_run)
      @step_run = step_run
    end

    def step_spent_cents
      spent(step_id: @step_run.step_id)
    end

    def run_spent_cents
      spent
    end

    # The run and every run it started, whatever the depth: the number a cap on the root is held to.
    # The root run and every run below it.
    def tree_spent_cents
      subtree_spent_cents(root_id)
    end

    def subtree_spent_cents(run_id)
      spent(subtree_of: run_id)
    end

    # The step cap first, then each run's cap from this run up to the root.
    def verdict(estimate_cents: 0, starting: false)
      estimate_cents = estimate_cents.to_i
      check(:step, @step_run.budget_cents, estimate_cents, starting) { step_spent_cents } || run_verdict(estimate_cents: estimate_cents, starting: starting)
    end

    # Every run holds the spend of the runs it started to its own cap: this run's as :run, the runs above it as :tree.
    def run_verdict(estimate_cents: 0, starting: false)
      @step_run.workflow_run.lineage.each_with_index do |run, depth|
        exceeded = check(depth.zero? ? :run : :tree, run.budget_cents, estimate_cents.to_i, starting, run_id: run.id) { subtree_spent_cents(run.id) }
        return exceeded if exceeded
      end
      nil
    end

    private

    def check(scope, cap, estimate, starting, run_id: nil)
      return unless cap

      spent = yield
      return unless spent >= cap || (starting && estimate.positive? && spent + estimate > cap)

      Exceeded.new(scope: scope, cap_cents: cap, spent_cents: spent, estimate_cents: starting ? estimate : 0, run_id: run_id)
    end

    def spent(step_id: nil, subtree_of: nil)
      scope = subtree_of ? "workflow_run_id IN (#{WorkflowRun.subtree_of(subtree_of).select(:id).to_sql})" : "workflow_run_id = :run_id"
      runs = "SELECT id, terminal_session_id FROM step_runs WHERE #{scope}#{' AND step_id = :step_id' if step_id}"
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { run_id: @step_run.workflow_run_id, step_id: step_id } ])
        SELECT
          (SELECT COALESCE(SUM(cost_cents), 0) FROM usage_statistics
            WHERE terminal_session_id IN (SELECT terminal_session_id FROM (#{runs}) usage_runs))
          + (SELECT COALESCE(SUM(estimated_cost_cents), 0) FROM action_calls
              WHERE step_run_id IN (SELECT id FROM (#{runs}) estimate_runs))
      SQL
      ApplicationRecord.connection.select_value(sql).to_i
    end

    def root_id
      run = @step_run.workflow_run
      run.root_run_id || run.id
    end
  end
end
