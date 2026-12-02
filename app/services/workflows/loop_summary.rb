# frozen_string_literal: true

module Workflows
  # What the run page shows of a For each step run: the count of items in each state and one row per item with the run it
  # started. An item is `waiting` when its run is held up by a step waiting for a person (an approval).
  module LoopSummary
    KEY_MAX = 80
    STATUSES = %w[completed failed running waiting not_started cancelled].freeze

    module_function

    # `run_path` turns a child run into the path of its page.
    def of(step_run, run_path:)
      return unless step_run.loop_items.is_a?(Array)

      runs = LoopItems.runs(step_run)
      items = step_run.loop_items.map do |entry|
        run = runs[entry["index"]]
        { index: entry["index"], key: entry["key"].to_s.truncate(KEY_MAX), status: status(entry, run),
          run_id: run&.id, run_path: run && run_path.call(run) }
      end
      counts = items.map { |item| item[:status] }.tally
      { total: items.size, completed: counts.fetch("completed", 0), failed: counts.fetch("failed", 0),
        running: counts.fetch("running", 0), waiting: counts.fetch("waiting", 0), not_started: counts.fetch("not_started", 0),
        cancelled: counts.fetch("cancelled", 0), items: items }
    end

    def status(entry, run)
      return (entry["not_started"] || entry["stop"] == "budget" ? "not_started" : "failed") unless run
      return "completed" if run.completed?
      return "not_started" if entry["not_started"] || run.pending?
      return "failed" if run.failed?
      return "cancelled" if run.cancelled?

      run.step_runs.any?(&:waiting_input?) ? "waiting" : "running"
    end
  end
end
