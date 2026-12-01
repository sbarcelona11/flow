# frozen_string_literal: true

module Workflows
  # Which items of a For each need no new run. An item is matched against the items of every earlier step run it may repeat,
  # nearest first: the earlier attempts of the same step in the same run (by position), or every run of the retry chain
  # (by key, or, when the step has no item_key, by value, counting duplicates). Each run is taken by at most one item.
  #
  # - A run that completed is kept (`run_id`, `reused_from`), and only when the value and the body's version are the same,
  #   so a changed item or a changed workflow runs again. Nothing is started for it, so no client is sent a second report.
  # - A run that is still open blocks the item (`earlier_run_id`), whether or not it matches in value and version: no
  #   second run is started beside it. `earlier_reusable` says whether it may be kept once it completed.
  module LoopReuse
    module_function

    # `sources` are the earlier step runs, nearest first.
    def apply(step_run, items, sources, by:, body_fingerprint: nil)
      candidates = candidates_of(step_run, sources)
      taken = Set.new
      items.map do |item|
        found = candidates.select { |candidate| matching?(by, candidate, item) && !taken.include?(candidate[:run].id) }
        done = found.find { |candidate| candidate[:run].completed? && reusable?(by, candidate, item, body_fingerprint) }
        blocked = found.find { |candidate| open?(candidate[:run]) } unless done
        if done
          taken << done[:run].id
          item.merge("run_id" => done[:run].id, "reused_from" => done[:source].id, "body_fingerprint" => done[:version])
        elsif blocked
          taken << blocked[:run].id
          item.merge("earlier_run_id" => blocked[:run].id, "earlier_reusable" => reusable?(by, blocked, item, body_fingerprint),
                     "earlier_body_fingerprint" => blocked[:version])
        elsif by == :value && (stray = candidates.find { |candidate| open?(candidate[:run]) && !taken.include?(candidate[:run].id) })
          item.merge("earlier_run_id" => stray[:run].id, "earlier_reusable" => false, "earlier_body_fingerprint" => stray[:version], "earlier_other" => true)
        else
          item
        end
      end
    end

    # A run an item may not be started beside: running or paused, or pending while the step run that made it is unfinished.
    # A pending row whose step run ended was never handed to Temporal, or was cancelled with the loop (ChildRuns cancels the
    # queued rows when it stops one); a path that ends the node with a child still pending must cancel it first.
    def open?(run)
      return true if %w[running paused].include?(run.state)

      run.pending? && StepRun::UNFINISHED_STATES.include?(run.parent_step_run&.state.to_s)
    end

    def candidates_of(step_run, sources)
      project_id = step_run.workflow_run.project_id
      body_id = step_run.step.kind_config["workflow_id"]
      owns = sources.to_h { |source| [ source.id, source.child_runs.pluck(:item_index, :id).to_h ] }
      ids = sources.flat_map { |source| source.loop_items.flat_map { |entry| entry.values_at("run_id", "earlier_run_id") } + owns[source.id].values }.compact
      runs = WorkflowRun.includes(:parent_step_run).where(id: ids, project_id: project_id, workflow_id: body_id).index_by(&:id)
      sources.flat_map do |source|
        source.loop_items.filter_map do |entry|
          id = entry["run_id"] || owns[source.id][entry["index"]]
          via_earlier = id.nil?
          run = runs[id || entry["earlier_run_id"]]
          next unless run

          { source: source, entry: entry, run: run, version: entry["body_fingerprint"] || entry["earlier_body_fingerprint"],
            kept: !(via_earlier && entry["earlier_reusable"] == false) }
        end
      end
    end

    def matching?(by, candidate, item)
      entry = candidate[:entry]
      case by
      when :index then entry["index"] == item["index"]
      when :key then entry["key"] == item["key"]
      else canonical(entry["value"]) == canonical(item["value"])
      end
    end

    def reusable?(by, candidate, item, body_fingerprint)
      return candidate[:kept] if by == :index

      candidate[:kept] && candidate[:version] == body_fingerprint && (by == :value || canonical(candidate[:entry]["value"]) == canonical(item["value"]))
    end

    # Numbers compare by value (1 and 1.0, 1e15 and 1000000000000000 are one number, as in the jsonb the snapshot lives in);
    # object keys compare without their order; an object and a list are never the same.
    def canonical(value)
      case value
      when Hash then [ "h", value.sort_by { |key, _| key.to_s }.map { |key, inner| [ key.to_s, canonical(inner) ] } ].to_json
      when Array then [ "a", value.map { |inner| canonical(inner) } ].to_json
      when Float then value.finite? ? decimal(BigDecimal(value.to_json)) : value.to_json
      when Integer then decimal(BigDecimal(value))
      else value.to_json
      end
    end

    # Numbers compare as the decimal their JSON text reads as (a Float is written in its shortest form), which is what jsonb keeps: 1e23 from a file and the same
    # number read back from the database are one value, and so are 1 and 1.0.
    def decimal(number) = number.zero? ? "0" : number.to_s("F").sub(/\.0\z/, "")

    private_class_method :decimal, :candidates_of, :matching?, :reusable?, :canonical
  end
end
