# frozen_string_literal: true

module Actions
  # A `send` or `irreversible` action runs only after an approval step: one of
  # its direct dependencies must be an approval step of the same workflow (D4).
  #
  # Checked over the whole workflow, not per step, because every bulk writer
  # (WorkflowStepSync, the template installer, the duplicator) saves steps first
  # and wires their dependencies after; and because removing or retyping the
  # approval step breaks the rule without touching the action. Versions runs it
  # on every workflow write (Versions::WritePathCoverageTest keeps them there).
  module Governance
    NAMED = { "send" => "A send action", "irreversible" => "An irreversible action" }.freeze

    module_function

    def verify!(workflow)
      steps = Step.where(workflow_id: workflow.id).not_deleted.to_a
      approvals = steps.select { |step| blocking_approval?(step) }.to_set(&:id)
      offender = steps.find do |step|
        step.action? && Effect.needs_approval?(step.kind_config["effect"]) &&
          step.depends_on_step_ids.none? { |id| approvals.include?(id) }
      end
      if offender
        offender.errors.add(:base, message(offender.kind_config["effect"]))
        raise ActiveRecord::RecordInvalid, offender
      end

      verify_branches!(steps, approvals)
    end

    # A condition's branch that was not taken skips its steps, so an approval that sits on the other branch is skipped
    # too and would not stand between the condition and the action. A step after both branches (a join) runs on either
    # verdict, and an approval before the join does not hold it: the action goes on one branch after its own approval, or
    # behind an approval that itself follows the join (it carries both branches, so it runs only if one branch ran and a
    # human approved it).
    def verify_branches!(steps, approvals)
      via = Workflows::BranchPaths.static(steps)
      upstream = Workflows::BranchPaths.upstream(steps)
      by_id = steps.index_by(&:id)
      steps.each do |step|
        next unless step.action? && Effect.needs_approval?(step.kind_config["effect"])

        problem = branch_problem(step, via, upstream, approvals, by_id)
        next unless problem

        step.errors.add(:base, problem.first, message: problem.last)
        raise ActiveRecord::RecordInvalid, step
      end
      nil
    end

    def branch_problem(step, via, upstream, approvals, by_id)
      guards = step.depends_on_step_ids.select { |id| approvals.include?(id) }
      branch_rule(step.kind_config["effect"], via.fetch(step.id, Set.new), guards, via, upstream, ->(id) { condition_name(by_id, id) })
    end

    # The rule over any graph (step ids here, package keys in a template): `paths` are the `[condition, branch]` pairs the
    # action sits behind, `guards` its direct blocking approvals.
    def branch_rule(effect, paths, guards, via, upstream, name_of)
      named = NAMED.fetch(effect)
      joined = paths.map(&:first).uniq.find do |id|
        paths.include?([ id, "then" ]) && paths.include?([ id, "else" ]) &&
          guards.none? { |guard| via.fetch(guard, Set.new).superset?(Set[[ id, "then" ], [ id, "else" ]]) }
      end
      if joined
        return [ :send_on_join, "#{named} can't run after both branches of #{name_of.call(joined)} unless it is behind an approval that follows them: put it on one branch, or make it depend on an approval that follows the join." ]
      end

      uncovered = paths.find do |id, branch|
        guards.none? { |guard| via.fetch(guard, Set.new).include?([ id, branch ]) || upstream.fetch(id, Set.new).include?(guard) }
      end
      return nil unless uncovered

      [ :send_approval_branch, "#{named} and its approval must be on the same branch of #{name_of.call(uncovered.first)}, or the approval must come before it." ]
    end

    # A skipped step counts as done for the steps after it, so an approval that
    # is skipped on timeout or on rejection would let the action run unapproved.
    def blocking_approval?(step)
      step.kind_approval? && step.kind_config["on_timeout"] == "fail" && step.on_failure.to_s == "fail"
    end

    def condition_name(by_id, id) = by_id[id]&.name || "a condition"

    def message(effect) = "#{NAMED.fetch(effect)} must run after an approval step that stops the run when no one approves."
  end
end
