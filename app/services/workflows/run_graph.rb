# frozen_string_literal: true

module Workflows
  module RunGraph
    module_function

    def snapshot(workflow)
      steps = workflow.steps.not_deleted.reorder(:position).to_a
      live = steps.map(&:id)
      steps.to_h do |step|
        [ step.id.to_s, { "deps" => Array(step.depends_on_step_ids).map(&:to_i) & live,
                          "branches" => Hash(step.branch_dependencies).select { |key, _| live.include?(key.to_i) },
                          "condition" => BranchCheck.condition?(step),
                          "name" => step.name } ]
      end
    end

    def for(workflow_run)
      workflow_run.step_graph.presence || snapshot(workflow_run.workflow)
    end
  end
end
