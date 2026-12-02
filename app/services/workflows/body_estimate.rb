# frozen_string_literal: true

module Workflows
  # What one run of a workflow used as a body is expected to cost and do, for the node that runs it: the sum of the
  # estimates of its priced action steps with their stored arguments, whether it also runs agent steps (which cannot be
  # priced beforehand), and the strictest effect among its steps.
  module BodyEstimate
    module_function

    def of(workflow, seen = Set.new)
      return { cents: 0, agents: false, effect: "read" } unless seen.add?(workflow.id)

      steps = workflow.steps.not_deleted.to_a
      project = workflow.scope if workflow.scope_type == "Project"
      parts = steps.filter_map { |step| part(step, project, seen) }
      { cents: parts.sum { |part| part[:cents] }, agents: steps.any?(&:kind_agent?) || parts.any? { |part| part[:agents] },
        effect: parts.map { |part| part[:effect] }.max_by { |effect| Step::ACTION_EFFECTS.index(effect) } || "read" }
    end

    # The For each steps of a workflow, for the form that starts it: the item cap and what one item is expected to cost.
    def loops(workflow)
      workflow.visible_steps.select { |step| step.kind_run_workflow? && ForEach.present?(step.kind_config) }.map do |step|
        body = RunWorkflowCheck.body_of(workflow, step.kind_config["workflow_id"])
        estimate = body ? of(body) : { cents: 0, agents: false }
        { step_id: step.id, step_name: step.name, body_name: body&.name, max_items: ForEach.max_items(step.kind_config),
          cents: estimate[:cents], agents: estimate[:agents] }
      end
    end

    def part(step, project, seen)
      return nested(step, project, seen) if step.kind_run_workflow?
      return unless step.action?

      config = step.kind_config
      { cents: priced_cents(project, config), agents: false, effect: config["effect"].presence || "read" }
    end

    def nested(step, project, seen)
      body = RunWorkflowCheck.body_of(step.workflow, step.kind_config.to_h["workflow_id"]) if project
      body && of(body, seen.dup)
    end

    def priced_cents(project, config)
      return 0 if project.nil? || Nodes::Contract::DATA_TARGETS.include?(config["target"])

      operation = Actions::Catalog.new(project).resolve(config)&.operation
      return 0 unless operation

      block = config["block"].presence && Modules::Registry.new(project).block_cost_cents(config["block"].to_s)
      Budgets::Estimate.cents(operation: operation, arguments: config["arguments"].to_h, block_cents: block).to_i
    end
  end
end
