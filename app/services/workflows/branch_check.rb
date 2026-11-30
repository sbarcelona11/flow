# frozen_string_literal: true

module Workflows
  module BranchCheck
    module_function

    def verify!(workflow)
      steps = Step.where(workflow_id: workflow.id).not_deleted.to_a
      conditions = steps.select { |step| condition?(step) }.to_set(&:id)
      offender = steps.find { |step| Hash(step.branch_dependencies).keys.any? { |key| !conditions.include?(key.to_i) } }
      return nil unless offender

      offender.errors.add(:base, :branch_from_non_condition, message: "Only a Condition has then and else branches.")
      raise ActiveRecord::RecordInvalid, offender
    end

    def condition?(step) = step.action? && step.kind_config.to_h["target"] == "condition"
  end
end
