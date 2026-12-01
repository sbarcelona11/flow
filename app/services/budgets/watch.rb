# frozen_string_literal: true

module Budgets
  # The fast path behind usage telemetry: when a step session's usage may have reached a
  # cap, enqueue the enforcer instead of waiting for the monitor's next pass. It runs inside
  # UsageStatistics::Accumulator, so it reads one row, then the run's lineage and one spend query per
  # capped run, and nothing in it may fail the ingestion of usage.
  module Watch
    # @param cost_cents [Integer, nil] the session's own total after this batch
    def self.recorded(terminal_session, cost_cents)
      return unless terminal_session.workflow_step?

      step_cap, run_id = StepRun.where(terminal_session_id: terminal_session.id).limit(1).pick("step_runs.budget_cents", "step_runs.workflow_run_id")
      crossed = (step_cap && cost_cents.to_i >= step_cap) || (run_id && Ledger.run_cap_reached?(run_id))
      Budgets::EnforceJob.perform_later(terminal_session.id, run_id) if crossed
    rescue StandardError => e
      Rails.logger.warn("[Budgets::Watch] session=#{terminal_session.id} not checked: #{e.class}: #{e.message}")
    end
  end
end
