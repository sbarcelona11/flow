# frozen_string_literal: true

module Actions
  # An action's `{{output:<step>:<name>}}` arguments must read a file an earlier step declares, or the run would only
  # find out when the step starts. Checked over the whole workflow like Governance, because every bulk writer saves
  # steps first and wires their dependencies after, and because removing a step or a dependency breaks the rule without
  # touching the action. Versions runs it on every workflow write.
  module OutputReferences
    module_function

    def verify!(workflow)
      steps = Step.where(workflow_id: workflow.id).not_deleted
      return nil unless steps.where(kind: %w[action run_workflow]).exists? || steps.where.not(port_bindings: nil).exists?

      project = workflow.scope if workflow.scope_type == "Project"
      check = DataFlow::Check.for_workflow(workflow, project: project, **Triggers::OutputCatalog.check_options(workflow))
      issue = check.argument_issues.first || check.binding_reference_issues.first
      return nil unless issue

      offender = Step.find_by!(id: issue.step_key, workflow_id: workflow.id)
      offender.errors.add(:base, issue.message)
      raise ActiveRecord::RecordInvalid, offender
    end
  end
end
