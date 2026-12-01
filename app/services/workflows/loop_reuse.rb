# frozen_string_literal: true

module Workflows
  # Which items of a For each need no new run: the ones whose run already completed, in an earlier attempt of the same step
  # (matched by position) or in the run this one retries (matched by key, or, when the step has no item_key, by value; and
  # only when the value and the body's version are the same, so a changed item or a changed workflow runs again). Matching a
  # completed run never starts anything, so a client whose report was sent is not sent a second one.
  #
  # An item whose earlier run is still open is marked (`earlier_run_id`) so no second run is started beside it.
  module LoopReuse
    ACTIVE = %w[pending running paused].freeze

    module_function

    def apply(step_run, items, earlier, by:, body_version: nil)
      runs = candidate_runs(step_run, earlier)
      own = earlier.child_runs.pluck(:item_index, :id).to_h
      pool = by == :value ? value_pool(earlier.loop_items, body_version) : nil
      items.map do |item|
        source = pick(by, item, earlier.loop_items, pool, runs, own, body_version)
        run = source && runs[source["run_id"] || own[source["index"]]]
        if run&.completed?
          item.merge("run_id" => run.id, "reused_from" => earlier.id, "body_version" => source["body_version"])
        elsif run && ACTIVE.include?(run.state)
          item.merge("earlier_run_id" => run.id)
        else
          item
        end
      end
    end

    def pick(by, item, entries, pool, runs, own, body_version)
      case by
      when :index then entries[item["index"]]
      when :key
        source = entries.find { |entry| entry["key"] == item["key"] }
        source if source && matches?(source, item, body_version)
      else
        candidates = pool[canonical(item["value"])].to_a
        chosen = candidates.find { |source| runs[source["run_id"] || own[source["index"]]]&.completed? } || candidates.first
        candidates.delete(chosen)
        chosen
      end
    end

    # Equal items share a list, so each takes one run and two equal items never take the same one.
    def value_pool(entries, body_version)
      entries.select { |entry| entry["body_version"] == body_version }.group_by { |entry| canonical(entry["value"]) }
    end

    def candidate_runs(step_run, earlier)
      body_id = step_run.step.kind_config["workflow_id"]
      ids = earlier.loop_items.filter_map { |entry| entry["run_id"] } + earlier.child_runs.pluck(:id)
      WorkflowRun.where(id: ids, project_id: step_run.workflow_run.project_id, workflow_id: body_id).index_by(&:id)
    end

    def matches?(source, item, body_version)
      source["body_version"] == body_version && canonical(source["value"]) == canonical(item["value"])
    end

    # Numbers compare by value (1 and 1.0, 1e15 and 1000000000000000 are one number, as in the jsonb the snapshot lives in);
    # object keys compare without their order.
    def canonical(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.map { |key, inner| [ key.to_s, canonical(inner) ] }.to_json
      when Array then value.map { |inner| canonical(inner) }.to_json
      when Float then value.finite? && value == value.to_i ? value.to_i.to_json : value.to_json
      else value.to_json
      end
    end

    private_class_method :pick, :value_pool, :candidate_runs, :matches?, :canonical
  end
end
