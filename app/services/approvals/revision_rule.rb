# frozen_string_literal: true

module Approvals
  # A reviewer's "request another version" re-runs the one agent step an approval waits on, so an approval with
  # max_revisions above 0 needs exactly one agent step among its direct dependencies, must be the only step that
  # waits on it (any other would read the version before the revision), and that step must not be skipped for
  # outputs that already exist (its first version's outputs would skip every re-run).
  #
  # Checked over the whole workflow like Actions::Governance, because every bulk writer saves steps first and wires
  # their dependencies after. The template validator and the module graph check apply the same rule on package keys.
  module RevisionRule
    module_function

    # steps: key => { "kind", "depends_on" => [keys], "skip_policy" }. The problem with the approval at `key`, or nil.
    def problem(steps, key)
      producers = Array(steps.dig(key, "depends_on")).select { |dep| steps.key?(dep) && agent?(steps[dep]) }
      return "max_revisions above 0 needs exactly one agent step among the approval's direct dependencies" unless producers.one?

      producer = producers.first
      if steps.any? { |other, step| other != key && Array(step["depends_on"]).include?(producer) }
        return "max_revisions above 0 needs the approval to be the only step that waits on the agent step it re-runs"
      end
      return unless steps[producer]["skip_policy"].to_s == "if_outputs_exist"

      "max_revisions above 0 can't re-run an agent step whose skip_policy is if_outputs_exist"
    end

    def verify!(workflow)
      rows = Step.where(workflow_id: workflow.id).not_deleted.to_a
      revising = rows.select { |step| step.approval_max_revisions.positive? }
      return nil if revising.empty?

      steps = rows.to_h do |step|
        [ step.id, { "kind" => step.kind.to_s, "depends_on" => step.depends_on_step_ids, "skip_policy" => step.skip_policy.to_s } ]
      end
      revising.each do |approval|
        message = problem(steps, approval.id)
        next unless message

        approval.errors.add(:kind_config, message)
        raise ActiveRecord::RecordInvalid, approval
      end
      nil
    end

    # A consumer of a block's agent output that a revising approval of the same block re-runs must wait on that
    # approval: waiting on the agent step itself breaks the "only step that waits on it" rule above.
    def anchors(rows)
      by_id = rows.index_by(&:id)
      rows.each_with_object({}) do |approval, map|
        instance = approval.composite.to_h["instance"]
        next unless instance && approval.approval_max_revisions.positive?

        producers = approval.depends_on_step_ids.filter_map { |id| by_id[id] }.select { |step| step.kind.to_s == "agent" }
        next unless producers.one? && producers.first.composite.to_h["instance"] == instance

        map[producers.first.id] = approval.id
      end
    end

    def agent?(step) = (step["kind"].presence || "agent").to_s == "agent"
  end
end
