# frozen_string_literal: true

module Workflows
  # Which items of a For each need no new run: the ones whose run already completed, in an earlier attempt of the same step
  # (matched by position) or in the run this one retries (matched by key, and only when the value and the body's version
  # are the same, so a changed item or a changed workflow runs again). Matching a completed run never starts anything, so a
  # client whose report was sent is not sent a second one.
  module LoopReuse
    module_function

    def apply(step_run, items, earlier, by:, body_version: nil)
      runs = completed_runs(step_run, earlier)
      own = earlier.child_runs.pluck(:item_index, :id).to_h
      earlier_entries = earlier.loop_items
      items.map do |item|
        source = by == :index ? earlier_entries[item["index"]] : earlier_entries.find { |entry| entry["key"] == item["key"] }
        run = source && runs[source["run_id"] || own[source["index"]]]
        next item unless run && (by == :index || matches?(source, item, body_version))

        item.merge("run_id" => run.id, "reused_from" => earlier.id, "body_version" => source["body_version"])
      end
    end

    def completed_runs(step_run, earlier)
      body_id = step_run.step.kind_config["workflow_id"]
      ids = earlier.loop_items.filter_map { |entry| entry["run_id"] } + earlier.child_runs.pluck(:id)
      WorkflowRun.where(id: ids, project_id: step_run.workflow_run.project_id, workflow_id: body_id, state: "completed").index_by(&:id)
    end

    def matches?(source, item, body_version)
      source["body_version"] == body_version && canonical(source["value"]) == canonical(item["value"])
    end

    def canonical(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.map { |key, inner| [ key.to_s, canonical(inner) ] }.to_json
      when Array then value.map { |inner| canonical(inner) }.to_json
      else value.to_json
      end
    end

    private_class_method :completed_runs, :matches?, :canonical
  end
end
